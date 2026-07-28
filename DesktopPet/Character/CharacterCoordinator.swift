import AppKit
import Combine

enum CharacterRendererSurface: Equatable, Sendable {
    case nativeFallback
    case webView

    init(status: CharacterWebViewHostStatus) {
        self = status == .ready ? .webView : .nativeFallback
    }
}

struct CharacterRenderPolicyInputs: Equatable, Sendable {
    var isPaused: Bool
    var isScreenAsleep: Bool
    var isCharacterOccluded: Bool
    var hasActiveTool: Bool
    var hasAttention: Bool
    var hasDirectInteraction: Bool
    var health: PetPresentationHealth

    var policy: CharacterRenderPolicy {
        if isPaused || isScreenAsleep || isCharacterOccluded {
            return .suspended
        }
        if
            hasActiveTool
                || hasAttention
                || hasDirectInteraction
                || health == .working
                || health == .needsApproval
                || health == .needsInput
                || health == .needsAttention
        {
            return .active
        }
        return .idle
    }
}

enum CharacterRenderLifecycleEvent: Equatable, Sendable {
    case screenSleep
    case screenWake
    case occlusionChanged(isVisible: Bool)
    case pointerPresenceChanged(Bool)
    case pointerPressChanged(Bool)

    init?(workspaceNotificationName: Notification.Name) {
        switch workspaceNotificationName {
        case NSWorkspace.screensDidSleepNotification:
            self = .screenSleep
        case NSWorkspace.screensDidWakeNotification:
            self = .screenWake
        default:
            return nil
        }
    }
}

enum LiveVoiceLifecyclePolicy {
    static func endReason(
        forWorkspaceNotification name: Notification.Name
    ) -> LiveVoiceEndReason? {
        switch name {
        case NSWorkspace.willSleepNotification:
            .systemSleep
        case NSWorkspace.sessionDidResignActiveNotification:
            .sessionLock
        default:
            nil
        }
    }
}

struct CharacterRenderLifecycleState: Equatable, Sendable {
    private(set) var isScreenAsleep = false
    private(set) var isCharacterOccluded = false
    private var isPointerPresent = false
    private var isPointerPressed = false

    var hasDirectInteraction: Bool {
        isPointerPresent || isPointerPressed
    }

    mutating func apply(_ event: CharacterRenderLifecycleEvent) -> Bool {
        let previous = self
        switch event {
        case .screenSleep:
            isScreenAsleep = true
            isPointerPresent = false
            isPointerPressed = false
        case .screenWake:
            isScreenAsleep = false
        case let .occlusionChanged(isVisible):
            isCharacterOccluded = !isVisible
            if !isVisible {
                isPointerPresent = false
                isPointerPressed = false
            }
        case let .pointerPresenceChanged(isPresent):
            isPointerPresent = isPresent
        case let .pointerPressChanged(isPressed):
            isPointerPressed = isPressed
        }
        return self != previous
    }
}

@MainActor
final class CharacterCoordinator: NSObject {
    private let session: PetSession
    private let petPanelController: PetPanelController
    private let settingsModel: CharacterSettingsModel
    private let preferencesStore: any CharacterPreferencesStoring
    private let bundle: Bundle

    private var preferences: CharacterPreferences
    private var rendererStatus: CharacterWebViewHostStatus = .loading
    private var webViewHost: CharacterWebViewHost?
    private var hostRecreationFailed = false
    private var characterPanel: CharacterPanel!
    private var conversationController: (any CharacterConversationControlling)?
    private var stateAdapter: CharacterStateAdapter!
    private var statusItem: NSStatusItem?
    private var cancellables: Set<AnyCancellable> = []
    private var disposed = false
    private var renderLifecycle = CharacterRenderLifecycleState()
    private var dancing = false
    private lazy var nativeFallbackView = CharacterNativeFallbackView(frame: .zero)

    private var isRetryAvailable: Bool {
        webViewHost != nil
            || (!hostRecreationFailed && CharacterWebViewHost.resourceURL(in: bundle) != nil)
    }

    init(
        session: PetSession,
        petPanelController: PetPanelController,
        settingsModel: CharacterSettingsModel,
        preferencesStore: any CharacterPreferencesStoring =
            UserDefaultsCharacterPreferencesStore(),
        legacyPositionStore: any CharacterLegacyPositionStoring =
            UserDefaultsCharacterLegacyPositionStore(),
        bundle: Bundle = .main
    ) {
        self.session = session
        self.petPanelController = petPanelController
        self.settingsModel = settingsModel
        self.preferencesStore = preferencesStore
        self.bundle = bundle

        let screens = NSScreen.screens.map(\.characterGeometry)
        let loaded = preferencesStore.load()
        preferences = CharacterPreferencesMigration.loadAndMigrate(
            store: preferencesStore,
            legacy: legacyPositionStore,
            characterSize: loaded.scale.windowSize,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        )
        if preferences.resetLaunchControls() {
            _ = preferencesStore.save(preferences)
        }
        super.init()
        settingsModel.delegate = self
        configureShell()
    }

    static func snapshotConfiguration(
        preferences: CharacterPreferences,
        systemReducedMotion: Bool,
        renderPolicy: CharacterRenderPolicy,
        dancing: Bool
    ) -> CharacterSnapshotConfiguration {
        CharacterSnapshotConfiguration(
            reducedMotion: preferences.forceReducedMotion || systemReducedMotion,
            renderPolicy: renderPolicy,
            avatar: preferences.avatar,
            scale: preferences.scale,
            dancing: dancing
        )
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        settingsModel.delegate = nil
        cancellables.removeAll()
        stateAdapter?.dispose()
        stateAdapter = nil
        conversationController?.dispose()
        conversationController = nil
        webViewHost?.dispose()
        webViewHost = nil
        characterPanel?.interactionOverlay.delegate = nil
        session.liveVoice.installMediaMount(nil)
        characterPanel?.orderOut(nil)
        characterPanel?.close()
        characterPanel = nil
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
    }

    private func configureShell() {
        let frame = resolvedCharacterFrame()
        let host = CharacterWebViewHost(frame: .zero, bundle: bundle)
        webViewHost = host
        rendererStatus = host == nil ? .fallback : .loading

        if let host {
            host.delegate = self
        }

        characterPanel = CharacterPanel(frame: frame, rendererView: nativeFallbackView)
        session.liveVoice.installMediaMount(characterPanel)
        characterPanel.interactionOverlay.delegate = self
        characterPanel.ignoresMouseEvents = preferences.clickThrough
        conversationController = ConversationPanelController(session: session)
        conversationController?.setSettingsPresented(!session.isCollapsed)
        positionConversationPanel()

        stateAdapter = CharacterStateAdapter(
            onSnapshot: { [weak self] snapshot in
                self?.webViewHost?.replaceSnapshot(snapshot)
            },
            onEvent: { [weak self] event in
                self?.webViewHost?.enqueue(event)
            }
        )
        stateAdapter.hydrate(
            presentation: session.presentationState,
            liveAssistantSpeaking: session.liveVoice.presentation.assistantIsSpeaking,
            configuration: currentSnapshotConfiguration()
        )

        configureStatusItem()
        observeState()
        publishSettingsState()
        characterPanel.orderFrontRegardless()
        updateCharacterOcclusion()

        if !session.isCollapsed {
            positionPetPanel()
        }
        if !session.presentationState.pendingAttentionRequests.isEmpty {
            presentPetPanelForAttention()
        }
    }

    private func observeState() {
        session.$presentationState
            .dropFirst()
            .sink { [weak self] presentation in
                guard let self, !self.disposed else { return }
                let hasAttention = !presentation.pendingAttentionRequests.isEmpty
                if hasAttention {
                    self.conversationController?.collapse()
                    self.positionPetPanel()
                }
                self.stateAdapter.update(
                    presentation: presentation,
                    liveAssistantSpeaking:
                        self.session.liveVoice.presentation.assistantIsSpeaking,
                    configuration: self.currentSnapshotConfiguration()
                )
                if hasAttention {
                    self.petPanelController.presentForPendingRequest()
                }
            }
            .store(in: &cancellables)

        session.$isCollapsed
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] collapsed in
                guard let self, !self.disposed else { return }
                self.conversationController?.setSettingsPresented(!collapsed)
                if !collapsed {
                    self.positionPetPanel()
                }
            }
            .store(in: &cancellables)

        session.liveVoice.$presentation
            .map(\.assistantIsSpeaking)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] assistantIsSpeaking in
                guard let self, !self.disposed else { return }
                self.stateAdapter.update(
                    presentation: self.session.presentationState,
                    liveAssistantSpeaking: assistantIsSpeaking,
                    configuration: self.currentSnapshotConfiguration()
                )
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(
            for: NSApplication.didChangeScreenParametersNotification
        )
        .sink { [weak self] _ in
            self?.repositionCharacter()
        }
        .store(in: &cancellables)

        NotificationCenter.default.publisher(
            for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        )
        .sink { [weak self] _ in
            self?.publishCurrentState()
        }
        .store(in: &cancellables)

        let workspaceNotifications = NSWorkspace.shared.notificationCenter
        workspaceNotifications.publisher(for: NSWorkspace.screensDidSleepNotification)
            .merge(
                with: workspaceNotifications.publisher(
                    for: NSWorkspace.screensDidWakeNotification
                )
            )
            .compactMap {
                CharacterRenderLifecycleEvent(workspaceNotificationName: $0.name)
            }
            .sink { [weak self] event in
                self?.applyRenderLifecycle(event)
            }
            .store(in: &cancellables)

        workspaceNotifications.publisher(for: NSWorkspace.willSleepNotification)
            .merge(
                with: workspaceNotifications.publisher(
                    for: NSWorkspace.sessionDidResignActiveNotification
                )
            )
            .compactMap {
                LiveVoiceLifecyclePolicy.endReason(
                    forWorkspaceNotification: $0.name
                )
            }
            .sink { [weak self] reason in
                self?.session.stopVoiceForLifecycle(reason)
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(
            for: NSWindow.didChangeOcclusionStateNotification,
            object: characterPanel
        )
        .sink { [weak self] _ in
            self?.updateCharacterOcclusion()
        }
        .store(in: &cancellables)
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(
            systemSymbolName: "pawprint.fill",
            accessibilityDescription: "Desktop Pet"
        )
        item.button?.toolTip = "Desktop Pet"
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        item.menu = menu
        statusItem = item
        updateStatusMenu(menu)
    }

    private func updateStatusMenu(_ menu: NSMenu) {
        let state = session.liveVoice.state
        menu.removeAllItems()
        for command in CharacterStatusMenuPolicy.commands(for: state) {
            let item: NSMenuItem
            switch command {
            case .openPanel:
                item = menuItem("Open Panel", action: #selector(openPanelAction(_:)))
            case .muteVoice:
                item = menuItem("Mute", action: #selector(muteVoiceAction(_:)))
            case .unmuteVoice:
                item = menuItem("Unmute", action: #selector(unmuteVoiceAction(_:)))
            case .endVoice:
                item = menuItem("End Voice", action: #selector(endVoiceAction(_:)))
            case .quit:
                item = menuItem("Quit", action: #selector(quit(_:)))
            }
            item.isEnabled = CharacterStatusMenuPolicy.isEnabled(command, for: state)
            menu.addItem(item)
        }
    }

    private func menuItem(
        _ title: String,
        action: Selector
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func currentSnapshotConfiguration() -> CharacterSnapshotConfiguration {
        let presentation = session.presentationState
        let renderPolicy = CharacterRenderPolicyInputs(
            isPaused: preferences.pausedAnimations,
            isScreenAsleep: renderLifecycle.isScreenAsleep,
            isCharacterOccluded: renderLifecycle.isCharacterOccluded,
            hasActiveTool: presentation.activeToolCount > 0,
            hasAttention: !presentation.pendingAttentionRequests.isEmpty,
            hasDirectInteraction: renderLifecycle.hasDirectInteraction,
            health: presentation.health
        ).policy
        return Self.snapshotConfiguration(
            preferences: preferences,
            systemReducedMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            renderPolicy: renderPolicy,
            dancing: dancing
        )
    }

    private func publishCurrentState() {
        publishCurrentConfiguration()
        publishSettingsState()
    }

    private func publishSettingsState() {
        let systemReducedMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        settingsModel.publish(
            CharacterSettingsState(
                avatar: preferences.avatar,
                scale: preferences.scale,
                clickThrough: preferences.clickThrough,
                pausedAnimations: preferences.pausedAnimations,
                forceReducedMotion: preferences.forceReducedMotion,
                dancing: dancing,
                effectiveReducedMotion: preferences.forceReducedMotion || systemReducedMotion,
                rendererStatus: rendererStatus,
                retryAvailable: isRetryAvailable
            )
        )
    }

    private func applyRenderLifecycle(_ event: CharacterRenderLifecycleEvent) {
        guard !disposed, renderLifecycle.apply(event) else { return }
        publishCurrentConfiguration()
    }

    private func updateCharacterOcclusion() {
        guard characterPanel != nil else { return }
        applyRenderLifecycle(
            .occlusionChanged(isVisible: characterPanel.occlusionState.contains(.visible))
        )
    }

    private func publishCurrentConfiguration() {
        guard !disposed else { return }
        stateAdapter.update(
            presentation: session.presentationState,
            liveAssistantSpeaking: session.liveVoice.presentation.assistantIsSpeaking,
            configuration: currentSnapshotConfiguration()
        )
    }

    private func persistPreferences() {
        _ = preferencesStore.save(preferences)
    }

    private func resolvedCharacterFrame() -> NSRect {
        let screens = NSScreen.screens.map(\.characterGeometry)
        if let placement = CharacterPlacement.characterFrame(
            preferences: preferences,
            currentFrame: characterPanel?.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        ) {
            return placement.frame
        }
        let visibleFrame = NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        return NSRect(
            origin: CharacterPlacement.resetOrigin(
                size: preferences.scale.windowSize,
                in: visibleFrame
            ),
            size: preferences.scale.windowSize
        )
    }

    private func repositionCharacter() {
        guard !disposed else { return }
        characterPanel.setFrame(resolvedCharacterFrame(), display: true)
        saveCharacterPosition()
        positionConversationPanel()
        if petPanelController.isVisible {
            positionPetPanel()
        }
    }

    private func moveCharacter(by delta: NSPoint) {
        let proposed = characterPanel.frame.offsetBy(dx: delta.x, dy: delta.y)
        let screens = NSScreen.screens.map(\.characterGeometry)
        guard let screen = CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: proposed,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        ) else { return }
        let origin = CharacterPlacement.clampedOrigin(
            proposed.origin,
            size: proposed.size,
            in: screen.visibleFrame
        )
        characterPanel.setFrameOrigin(origin)
        saveCharacterPosition(on: screen)
        positionConversationPanel(on: screen)
        if petPanelController.isVisible {
            positionPetPanel(on: screen)
        }
    }

    private func saveCharacterPosition(on knownScreen: CharacterScreenGeometry? = nil) {
        let screens = NSScreen.screens.map(\.characterGeometry)
        let screen = knownScreen ?? CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: characterPanel.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        )
        guard
            let screen,
            let position = CharacterPlacement.normalizedPosition(
                for: characterPanel.frame.origin,
                size: characterPanel.frame.size,
                in: screen.visibleFrame
            )
        else { return }
        preferences.position = position
        preferences.screenNumber = screen.number
        persistPreferences()
    }

    private func positionPetPanel(
        on knownScreen: CharacterScreenGeometry? = nil
    ) {
        let screens = NSScreen.screens.map(\.characterGeometry)
        let screen = knownScreen ?? CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: characterPanel.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        )
        guard let screen else { return }
        petPanelController.setAnchor(
            characterFrame: characterPanel.frame,
            visibleFrame: screen.visibleFrame
        )
    }

    private func positionConversationPanel(
        on knownScreen: CharacterScreenGeometry? = nil
    ) {
        let screens = NSScreen.screens.map(\.characterGeometry)
        let screen = knownScreen ?? CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: characterPanel.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        )
        guard let screen else { return }
        conversationController?.setAnchor(
            characterFrame: characterPanel.frame,
            visibleFrame: screen.visibleFrame
        )
    }

    private func presentPetPanelForAttention() {
        conversationController?.collapse()
        positionPetPanel()
        petPanelController.presentForPendingRequest()
    }

    private func openPetPanelFromUser() {
        conversationController?.collapse()
        positionPetPanel()
        petPanelController.open(activate: true)
    }

    @objc private func openPanelAction(_ sender: Any?) {
        openPetPanelFromUser()
    }

    @objc private func muteVoiceAction(_ sender: Any?) {
        CharacterStatusMenuActionDispatcher.perform(.muteVoice, session: session)
    }

    @objc private func unmuteVoiceAction(_ sender: Any?) {
        CharacterStatusMenuActionDispatcher.perform(.unmuteVoice, session: session)
    }

    @objc private func endVoiceAction(_ sender: Any?) {
        CharacterStatusMenuActionDispatcher.perform(.endVoice, session: session)
    }

    private func setClickThrough(_ enabled: Bool) {
        guard preferences.clickThrough != enabled else { return }
        preferences.clickThrough = enabled
        characterPanel.ignoresMouseEvents = preferences.clickThrough
        persistPreferences()
        publishSettingsState()
    }

    private func setPausedAnimations(_ enabled: Bool) {
        guard preferences.pausedAnimations != enabled else { return }
        preferences.pausedAnimations = enabled
        persistPreferences()
        publishCurrentState()
    }

    private func setReducedMotion(_ enabled: Bool) {
        guard preferences.forceReducedMotion != enabled else { return }
        preferences.forceReducedMotion = enabled
        persistPreferences()
        publishCurrentState()
    }

    private func selectAvatar(_ avatar: CharacterAvatar) {
        guard preferences.avatar != avatar else { return }
        preferences.avatar = avatar
        persistPreferences()
        publishCurrentState()
    }

    private func selectScale(_ scale: CharacterScale) {
        guard preferences.scale != scale else { return }
        preferences.scale = scale
        persistPreferences()
        repositionCharacter()
        publishCurrentState()
    }

    private func setDancing(_ enabled: Bool) {
        guard dancing != enabled else { return }
        dancing = enabled
        publishCurrentState()
    }

    private func retryCharacter() {
        guard rendererStatus == .fallback, isRetryAvailable else { return }
        if let webViewHost {
            rendererStatus = .loading
            characterPanel.installRendererView(nativeFallbackView)
            webViewHost.retry()
            publishSettingsState()
            return
        }

        guard
            CharacterWebViewHost.resourceURL(in: bundle) != nil,
            let replacement = CharacterWebViewHost(frame: .zero, bundle: bundle)
        else {
            hostRecreationFailed = true
            rendererStatus = .fallback
            characterPanel.installRendererView(nativeFallbackView)
            publishSettingsState()
            return
        }
        replacement.delegate = self
        webViewHost = replacement
        hostRecreationFailed = false
        rendererStatus = .loading
        characterPanel.installRendererView(nativeFallbackView)
        publishSettingsState()
    }

    private func resetPosition() {
        let screens = NSScreen.screens.map(\.characterGeometry)
        guard let screen = CharacterPlacement.resolveScreen(
            savedNumber: preferences.screenNumber,
            referenceFrame: characterPanel.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        ) else { return }
        characterPanel.setFrameOrigin(
            CharacterPlacement.resetOrigin(
                size: characterPanel.frame.size,
                in: screen.visibleFrame
            )
        )
        saveCharacterPosition(on: screen)
        positionConversationPanel(on: screen)
        if petPanelController.isVisible {
            positionPetPanel(on: screen)
        }
    }

    @objc private func quit(_ sender: Any?) {
        NSApplication.shared.terminate(nil)
    }
}

extension CharacterCoordinator: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem?.menu, !disposed else { return }
        updateStatusMenu(menu)
    }
}

extension CharacterCoordinator: CharacterInteractionOverlayDelegate {
    func characterInteractionOverlayDidTogglePanel(_ overlay: CharacterInteractionOverlay) {
        if petPanelController.isVisible,
           !petPanelController.dismissForConversation()
        {
            return
        }
        conversationController?.activateFromCharacter()
    }

    func characterInteractionOverlayDidRequestOpenPanel(
        _ overlay: CharacterInteractionOverlay
    ) {
        openPetPanelFromUser()
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didDragBy delta: NSPoint
    ) {
        moveCharacter(by: delta)
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didHoverAt point: NSPoint?
    ) {
        applyRenderLifecycle(.pointerPresenceChanged(point != nil))
        webViewHost?.replacePointer(
            point.flatMap { CharacterPointer(x: $0.x, y: $0.y) }
        )
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didChangeDirectInteraction isActive: Bool
    ) {
        applyRenderLifecycle(.pointerPressChanged(isActive))
    }

}

extension CharacterCoordinator: CharacterSettingsModelDelegate {
    func characterSettingsModel(
        _ model: CharacterSettingsModel,
        didRequest intent: CharacterSettingsIntent
    ) {
        guard model === settingsModel, !disposed else { return }
        switch intent {
        case let .avatar(avatar):
            selectAvatar(avatar)
        case let .scale(scale):
            selectScale(scale)
        case let .clickThrough(enabled):
            setClickThrough(enabled)
        case let .pausedAnimations(enabled):
            setPausedAnimations(enabled)
        case let .reducedMotion(enabled):
            setReducedMotion(enabled)
        case let .dancing(enabled):
            setDancing(enabled)
        case .resetPosition:
            resetPosition()
        case .retryCharacter:
            retryCharacter()
        }
    }
}

extension CharacterCoordinator: CharacterWebViewHostDelegate {
    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didChangeStatus status: CharacterWebViewHostStatus
    ) {
        guard host === webViewHost else { return }
        rendererStatus = status
        switch CharacterRendererSurface(status: status) {
        case .webView:
            characterPanel.installRendererView(host.view)
        case .nativeFallback:
            characterPanel.installRendererView(nativeFallbackView)
        }
        publishSettingsState()
    }

    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didReceive message: CharacterRendererMessage
    ) {
        guard host === webViewHost else { return }
        if case .ready = message {
            stateAdapter.runtimeBecameReady(
                presentation: session.presentationState,
                liveAssistantSpeaking: session.liveVoice.presentation.assistantIsSpeaking,
                configuration: currentSnapshotConfiguration()
            )
        }
    }
}
