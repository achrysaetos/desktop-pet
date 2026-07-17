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
    private let preferencesStore: any CharacterPreferencesStoring
    private let bundle: Bundle

    private var preferences: CharacterPreferences
    private var panelSide: CharacterPanelSide?
    private var rendererStatus: CharacterWebViewHostStatus = .loading
    private var webViewHost: CharacterWebViewHost?
    private var hostRecreationFailed = false
    private var characterPanel: CharacterPanel!
    private var stateAdapter: CharacterStateAdapter!
    private var statusItem: NSStatusItem?
    private var cancellables: Set<AnyCancellable> = []
    private var disposed = false
    private var renderLifecycle = CharacterRenderLifecycleState()
    private lazy var nativeFallbackView = CharacterNativeFallbackView(frame: .zero)

    private var isRetryAvailable: Bool {
        webViewHost != nil
            || (!hostRecreationFailed && CharacterWebViewHost.resourceURL(in: bundle) != nil)
    }

    init(
        session: PetSession,
        petPanelController: PetPanelController,
        preferencesStore: any CharacterPreferencesStoring =
            UserDefaultsCharacterPreferencesStore(),
        legacyPositionStore: any CharacterLegacyPositionStoring =
            UserDefaultsCharacterLegacyPositionStore(),
        bundle: Bundle = .main
    ) {
        self.session = session
        self.petPanelController = petPanelController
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
        super.init()
        configureShell()
    }

    static func snapshotConfiguration(
        preferences: CharacterPreferences,
        panelSide: CharacterPanelSide?,
        systemReducedMotion: Bool,
        renderPolicy: CharacterRenderPolicy
    ) -> CharacterSnapshotConfiguration {
        CharacterSnapshotConfiguration(
            reducedMotion: preferences.forceReducedMotion || systemReducedMotion,
            renderPolicy: renderPolicy,
            avatar: preferences.avatar,
            scale: preferences.scale,
            panelSide: panelSide
        )
    }

    static func visibleCommands(
        _ commands: [CharacterMenuCommand],
        rendererStatus: CharacterWebViewHostStatus,
        retryAvailable: Bool = true
    ) -> [CharacterMenuCommand] {
        commands.filter { command in
            command != .retryCharacter
                || (rendererStatus == .fallback && retryAvailable)
        }
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        cancellables.removeAll()
        stateAdapter?.dispose()
        stateAdapter = nil
        webViewHost?.dispose()
        webViewHost = nil
        characterPanel?.interactionOverlay.delegate = nil
        characterPanel?.orderOut(nil)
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
        characterPanel.interactionOverlay.delegate = self
        characterPanel.ignoresMouseEvents = preferences.clickThrough

        stateAdapter = CharacterStateAdapter(
            celebrationState: preferences.celebrationState,
            persistCelebrationState: { [weak self] state in
                guard let self else { return }
                self.preferences.apply(state)
                self.persistPreferences()
            },
            onSnapshot: { [weak self] snapshot in
                self?.webViewHost?.replaceSnapshot(snapshot)
            },
            onEvent: { [weak self] event in
                self?.webViewHost?.enqueue(event)
            }
        )
        stateAdapter.hydrate(
            presentation: session.presentationState,
            configuration: currentSnapshotConfiguration()
        )

        configureStatusItem()
        observeState()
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
                    self.positionPetPanel(publishConfiguration: false)
                }
                self.stateAdapter.update(
                    presentation: presentation,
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
                if collapsed {
                    self.panelSide = nil
                    self.publishCurrentConfiguration()
                } else {
                    self.positionPetPanel()
                }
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
            self?.publishCurrentConfiguration()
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
        statusItem = item
        rebuildStatusMenu()
    }

    private func rebuildStatusMenu() {
        statusItem?.menu = makeMenu(commands: CharacterMenuCommand.statusCommands)
    }

    private func makeMenu(commands: [CharacterMenuCommand]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for command in Self.visibleCommands(
            commands,
            rendererStatus: rendererStatus,
            retryAvailable: isRetryAvailable
        ) {
            switch command {
            case .openPanel:
                menu.addItem(menuItem("Open Panel", action: #selector(openPanelAction(_:))))
            case .clickThrough:
                menu.addItem(
                    menuItem(
                        "Click Through",
                        action: #selector(toggleClickThrough(_:)),
                        isOn: preferences.clickThrough
                    )
                )
            case .pauseAnimations:
                menu.addItem(
                    menuItem(
                        "Pause Animations",
                        action: #selector(togglePausedAnimations(_:)),
                        isOn: preferences.pausedAnimations
                    )
                )
            case .reduceMotion:
                menu.addItem(
                    menuItem(
                        "Reduce Motion",
                        action: #selector(toggleReducedMotion(_:)),
                        isOn: preferences.forceReducedMotion
                    )
                )
            case .character:
                menu.addItem(characterSubmenuItem())
            case .size:
                menu.addItem(sizeSubmenuItem())
            case .retryCharacter:
                menu.addItem(
                    menuItem("Retry Character", action: #selector(retryCharacter(_:)))
                )
            case .resetPosition:
                menu.addItem(
                    menuItem("Reset Position", action: #selector(resetPosition(_:)))
                )
            case .quit:
                menu.addItem(menuItem("Quit", action: #selector(quit(_:))))
            }
        }
        return menu
    }

    private func menuItem(
        _ title: String,
        action: Selector,
        isOn: Bool = false
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.state = isOn ? .on : .off
        return item
    }

    private func characterSubmenuItem() -> NSMenuItem {
        let parent = NSMenuItem(title: "Character", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Character")
        for avatar in CharacterAvatar.allCases {
            let item = menuItem(
                avatar == .female ? "Female" : "Male",
                action: #selector(selectAvatar(_:)),
                isOn: preferences.avatar == avatar
            )
            item.representedObject = avatar.rawValue
            submenu.addItem(item)
        }
        parent.submenu = submenu
        return parent
    }

    private func sizeSubmenuItem() -> NSMenuItem {
        let parent = NSMenuItem(title: "Size", action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: "Size")
        for scale in CharacterScale.allCases {
            let title = scale.rawValue.prefix(1).uppercased() + scale.rawValue.dropFirst()
            let item = menuItem(
                title,
                action: #selector(selectScale(_:)),
                isOn: preferences.scale == scale
            )
            item.representedObject = scale.rawValue
            submenu.addItem(item)
        }
        parent.submenu = submenu
        return parent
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
            panelSide: panelSide,
            systemReducedMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            renderPolicy: renderPolicy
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
        on knownScreen: CharacterScreenGeometry? = nil,
        publishConfiguration: Bool = true
    ) {
        let screens = NSScreen.screens.map(\.characterGeometry)
        let screen = knownScreen ?? CharacterPlacement.resolveScreen(
            savedNumber: nil,
            referenceFrame: characterPanel.frame,
            screens: screens,
            mainScreenNumber: NSScreen.main?.characterGeometry.number
        )
        guard let screen else { return }
        let placement = CharacterPlacement.panelPlacement(
            characterFrame: characterPanel.frame,
            visibleFrame: screen.visibleFrame
        )
        petPanelController.setFrame(placement.frame)
        if panelSide != placement.side {
            panelSide = placement.side
            if publishConfiguration {
                publishCurrentConfiguration()
            }
        }
    }

    private func presentPetPanelForAttention() {
        positionPetPanel()
        petPanelController.presentForPendingRequest()
    }

    private func openPetPanelFromUser() {
        positionPetPanel()
        petPanelController.open(activate: true)
    }

    @objc private func openPanelAction(_ sender: Any?) {
        openPetPanelFromUser()
    }

    @objc private func toggleClickThrough(_ sender: Any?) {
        preferences.clickThrough.toggle()
        characterPanel.ignoresMouseEvents = preferences.clickThrough
        persistPreferences()
        rebuildStatusMenu()
    }

    @objc private func togglePausedAnimations(_ sender: Any?) {
        preferences.pausedAnimations.toggle()
        persistPreferences()
        publishCurrentConfiguration()
        rebuildStatusMenu()
    }

    @objc private func toggleReducedMotion(_ sender: Any?) {
        preferences.forceReducedMotion.toggle()
        persistPreferences()
        publishCurrentConfiguration()
        rebuildStatusMenu()
    }

    @objc private func selectAvatar(_ sender: NSMenuItem) {
        guard
            let rawValue = sender.representedObject as? String,
            let avatar = CharacterAvatar(rawValue: rawValue)
        else { return }
        preferences.avatar = avatar
        persistPreferences()
        publishCurrentConfiguration()
        rebuildStatusMenu()
    }

    @objc private func selectScale(_ sender: NSMenuItem) {
        guard
            let rawValue = sender.representedObject as? String,
            let scale = CharacterScale(rawValue: rawValue)
        else { return }
        preferences.scale = scale
        persistPreferences()
        repositionCharacter()
        publishCurrentConfiguration()
        rebuildStatusMenu()
    }

    @objc private func retryCharacter(_ sender: Any?) {
        if let webViewHost {
            rendererStatus = .loading
            characterPanel.installRendererView(nativeFallbackView)
            webViewHost.retry()
            rebuildStatusMenu()
            return
        }

        guard
            CharacterWebViewHost.resourceURL(in: bundle) != nil,
            let replacement = CharacterWebViewHost(frame: .zero, bundle: bundle)
        else {
            hostRecreationFailed = true
            rendererStatus = .fallback
            characterPanel.installRendererView(nativeFallbackView)
            rebuildStatusMenu()
            return
        }
        replacement.delegate = self
        webViewHost = replacement
        hostRecreationFailed = false
        rendererStatus = .loading
        characterPanel.installRendererView(nativeFallbackView)
        rebuildStatusMenu()
    }

    @objc private func resetPosition(_ sender: Any?) {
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
        if petPanelController.isVisible {
            positionPetPanel(on: screen)
        }
    }

    @objc private func quit(_ sender: Any?) {
        NSApplication.shared.terminate(nil)
    }
}

extension CharacterCoordinator: CharacterInteractionOverlayDelegate {
    func characterInteractionOverlayDidTogglePanel(_ overlay: CharacterInteractionOverlay) {
        if petPanelController.isVisible {
            petPanelController.toggleFromUser()
        } else {
            openPetPanelFromUser()
        }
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

    func characterInteractionOverlayRequestedMenu(
        _ overlay: CharacterInteractionOverlay,
        event: NSEvent
    ) {
        NSMenu.popUpContextMenu(
            makeMenu(commands: CharacterMenuCommand.contextCommands),
            with: event,
            for: overlay
        )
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
        rebuildStatusMenu()
    }

    func characterWebViewHost(
        _ host: CharacterWebViewHost,
        didReceive message: CharacterRendererMessage
    ) {
        guard host === webViewHost else { return }
        if case .ready = message {
            stateAdapter.runtimeBecameReady(
                presentation: session.presentationState,
                configuration: currentSnapshotConfiguration()
            )
        }
    }
}
