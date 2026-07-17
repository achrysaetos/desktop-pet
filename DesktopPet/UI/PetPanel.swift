import AppKit
import Combine
import SwiftUI

@MainActor
final class CompanionWindowController: NSObject {
    private static let defaultVisibleFrame = NSRect(x: 0, y: 0, width: 1_280, height: 800)

    let characterPanel: CharacterPanel
    let controlsPanel: ControlsPanel

    private let session: PetSession
    private let preferencesController: PetPreferencesController
    private let host: CharacterWebViewHost?
    private let surfaceView = CharacterSurfaceView()
    private let navigationController = CharacterNavigationController()
    private let behaviorCoordinator = CharacterBehaviorCoordinator()
    private let visibleFramesProvider: @MainActor () -> [NSRect]
    private let fallbackVisibleFrameProvider: @MainActor () -> NSRect

    private var preferencesCancellable: AnyCancellable?
    private var ephemeralPreferencesCancellable: AnyCancellable?
    private var sessionCancellable: AnyCancellable?
    private var notificationTokens: [NSObjectProtocol] = []
    private var currentPreferences: PetPreferences
    private var visibilityTracker = CharacterRenderVisibilityTracker()
    private var renderEnvironment = CharacterRenderEnvironment(
        panelOrdered: false,
        occlusionVisible: false,
        screenAwake: true,
        userSessionActive: true,
        terminating: false
    )
    private var isShuttingDown = false
    private var didShutdown = false
    private var isOperational: Bool { !isShuttingDown && !didShutdown }
    private var sessionUpdateScheduled = false
    private var currentSpeechBubble: CharacterSpeechBubble?
    private var requestedAvatar: CharacterAvatar?
    private var rendererReady = false
    private var currentAttentionMode: CharacterAttentionMode = .none
    private var pointerInteraction = CharacterPointerInteractionPolicy()
    private var lastAttentionTarget: CharacterAttentionTarget?
    private var pointerPollingTask: Task<Void, Never>?
    private var pointerPollingGeneration = 0
    private var configurationSubmissions = CharacterCommandSubmissionGeneration()
    private var intentSubmissions = CharacterCommandSubmissionGeneration()
    private var attentionSubmissions = CharacterCommandSubmissionGeneration()
    private var visibilitySubmissions = CharacterCommandSubmissionGeneration()
    private var reactionSubmissions = CharacterCommandSubmissionGeneration()
    private var ephemeralExpiryTask: Task<Void, Never>?
    private var ephemeralExpiryGeneration = 0
    private var effectiveReduceMotion = false

    init(
        session: PetSession,
        preferencesController: PetPreferencesController,
        hostFactory: @MainActor () -> CharacterWebViewHost? = {
            try? CharacterWebViewHost()
        },
        visibleFrames: @escaping @MainActor () -> [NSRect] = {
            NSScreen.screens.map(\.visibleFrame)
        },
        fallbackVisibleFrame: @escaping @MainActor () -> NSRect = {
            NSScreen.main?.visibleFrame ?? CompanionWindowController.defaultVisibleFrame
        }
    ) {
        self.session = session
        self.preferencesController = preferencesController
        host = hostFactory()
        visibleFramesProvider = visibleFrames
        fallbackVisibleFrameProvider = fallbackVisibleFrame
        currentPreferences = preferencesController.preferences

        let fallback = fallbackVisibleFrame()
        let frames = visibleFrames()
        let savedOrigin: NSPoint?
        if let x = currentPreferences.characterOriginX,
           let y = currentPreferences.characterOriginY {
            savedOrigin = NSPoint(x: x, y: y)
        } else {
            savedOrigin = nil
        }
        let characterFrame = CompanionGeometry.restoredCharacterFrame(
            savedOrigin: savedOrigin,
            size: currentPreferences.characterSize,
            visibleFrames: frames,
            fallbackVisibleFrame: fallback
        )
        let layout = CompanionGeometry.attachedLayout(
            characterFrame: characterFrame,
            visibleFrames: frames,
            fallbackVisibleFrame: fallback
        )
        characterPanel = CharacterPanel(contentRect: layout.characterFrame)
        controlsPanel = ControlsPanel(contentRect: layout.controlsFrame)

        super.init()

        characterPanel.contentView = surfaceView
        controlsPanel.contentViewController = NSHostingController(
            rootView: PetRootView(
                session: session,
                preferencesController: preferencesController,
                navigationController: navigationController
            ) { [weak self] hidden in
                self?.applyControlsVisibility(hidden: hidden, activate: false)
            } onRequestAnswer: { [weak self] request, answer in
                self?.answer(request, with: answer)
            } onCharacterSettingsAction: { [weak self] action in
                self?.handleCharacterSettingsAction(action)
            }
        )
        controlsPanel.setFrame(layout.controlsFrame, display: false)

        surfaceView.onDrag = { [weak self] proposedFrame in
            self?.moveCharacter(to: proposedFrame, persist: false)
        }
        surfaceView.onDragEnded = { [weak self] proposedFrame in
            self?.moveCharacter(to: proposedFrame, persist: true)
        }
        surfaceView.onClick = { [weak self] in
            self?.handleCharacterClick()
        }
        surfaceView.onPress = { [weak self] in
            guard let self, self.isOperational else { return }
            self.pointerInteraction.notePress()
        }
        surfaceView.onRetry = { [weak self] in
            self?.retryRenderer()
        }
        surfaceView.onBubbleClick = { [weak self] target in
            self?.openControls(for: target)
        }

        connectBehaviorCoordinator()
        effectiveReduceMotion = preferredReduceMotion

        if let host {
            host.onStateChange = { [weak self] state in
                self?.presentHostState(state)
            }
            host.commandBridge.onConfigurationApplied = { [weak self] configuration in
                self?.configurationApplied(configuration)
            }
            host.commandBridge.onConfigurationRejected = {
                [weak self] configuration, rejection in
                self?.configurationRejected(configuration, rejection: rejection)
            }
            presentHostState(host.state)
            configureHost()
        } else {
            surfaceView.showFallback(canRetry: false)
            behaviorCoordinator.setRendererFailed(true)
        }

        observePreferences()
        observeEphemeralPreferences()
        observeSession()
        installEnvironmentObservers()
        behaviorCoordinator.update(
            snapshot: session.characterSourceSnapshot,
            ambient: .greeting
        )
    }

    func show() {
        guard isOperational else { return }
        characterPanel.orderFrontRegardless()
        renderEnvironment.panelOrdered = true
        renderEnvironment.occlusionVisible = true
        applyControlsVisibility(
            hidden: preferencesController.preferences.controlsHidden,
            activate: false
        )
        publishRenderVisibility()

        DispatchQueue.main.async { [weak self] in
            self?.refreshOcclusion()
        }
    }

    func handleCharacterClick() {
        guard isOperational else { return }
        behaviorCoordinator.react(.click)
        let shouldHide = !preferencesController.preferences.controlsHidden
        preferencesController.update { $0.controlsHidden = shouldHide }
        applyControlsVisibility(hidden: shouldHide, activate: !shouldHide)
    }

    func shutdown() async {
        guard !didShutdown, !isShuttingDown else { return }
        isShuttingDown = true
        configurationSubmissions.invalidate()
        intentSubmissions.invalidate()
        attentionSubmissions.invalidate()
        visibilitySubmissions.invalidate()
        reactionSubmissions.invalidate()
        renderEnvironment.terminating = true
        surfaceView.isInteractionEnabled = false
        stopPointerPolling()
        cancelEphemeralExpiry()
        characterPanel.ignoresMouseEvents = false
        removeEnvironmentObservers()
        preferencesCancellable?.cancel()
        preferencesCancellable = nil
        ephemeralPreferencesCancellable?.cancel()
        ephemeralPreferencesCancellable = nil
        sessionCancellable?.cancel()
        sessionCancellable = nil
        behaviorCoordinator.shutdown()

        await host?.dispose()

        characterPanel.orderOut(nil)
        controlsPanel.orderOut(nil)
        characterPanel.close()
        controlsPanel.close()
        didShutdown = true
        isShuttingDown = false
    }

    private func observePreferences() {
        preferencesCancellable = preferencesController.$preferences
            .dropFirst()
            .sink { [weak self] preferences in
                Task { @MainActor [weak self] in
                    self?.apply(preferences: preferences)
                }
            }
    }

    private func observeEphemeralPreferences() {
        ephemeralPreferencesCancellable = Publishers.CombineLatest4(
            preferencesController.$quietModeUntil,
            preferencesController.$isClickThrough,
            preferencesController.$clickThroughUntil,
            preferencesController.$prefersReducedMotion
        )
        .dropFirst()
        .sink { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.applyEphemeralState()
            }
        }
    }

    private func apply(preferences: PetPreferences) {
        guard isOperational else { return }
        let previous = currentPreferences
        currentPreferences = preferences

        if preferences.characterSize != previous.characterSize {
            let frame = CompanionGeometry.resizedCharacterFrame(
                characterPanel.frame,
                to: preferences.characterSize,
                visibleFrames: currentVisibleFrames,
                fallbackVisibleFrame: currentFallbackVisibleFrame
            )
            moveCharacter(to: frame, persist: true)
        }
        if preferences.avatar != previous.avatar {
            configureHost()
        }
        if preferences.showsResponsePreviews != previous.showsResponsePreviews
            || preferences.showsNonActionableBubbles != previous.showsNonActionableBubbles
        {
            refreshSpeechVisibility()
        }
        applyControlsVisibility(hidden: preferences.controlsHidden, activate: false)
    }

    func refreshEphemeralState(at date: Date = Date()) {
        guard isOperational else { return }
        preferencesController.refreshEphemeralState(at: date)
        applyEphemeralState(now: date)
    }

    private func applyEphemeralState(now: Date = Date()) {
        guard isOperational else { return }
        characterPanel.ignoresMouseEvents = preferencesController.isClickThrough
        refreshSpeechVisibility()

        let reduceMotion = preferredReduceMotion
        if reduceMotion != effectiveReduceMotion {
            effectiveReduceMotion = reduceMotion
            configureHost()
        }

        updatePointerPolling()
        scheduleEphemeralExpiry(now: now)
    }

    private func applyControlsVisibility(hidden: Bool, activate: Bool) {
        guard isOperational else { return }
        attachControls()
        if hidden {
            controlsPanel.orderOut(nil)
        } else if activate {
            NSApp.activate(ignoringOtherApps: true)
            controlsPanel.makeKeyAndOrderFront(nil)
        } else if !controlsPanel.isVisible {
            controlsPanel.orderFrontRegardless()
        }
    }

    private func moveCharacter(to proposedFrame: NSRect, persist: Bool) {
        guard isOperational else { return }
        let frame = CompanionGeometry.clampedCharacterFrame(
            proposedFrame,
            visibleFrames: currentVisibleFrames,
            fallbackVisibleFrame: currentFallbackVisibleFrame
        )
        characterPanel.setFrame(frame, display: true)
        attachControls()
        if persist {
            session.saveCharacterOrigin(x: frame.minX, y: frame.minY)
        }
    }

    private func attachControls() {
        let layout = CompanionGeometry.attachedLayout(
            characterFrame: characterPanel.frame,
            visibleFrames: currentVisibleFrames,
            fallbackVisibleFrame: currentFallbackVisibleFrame
        )
        if characterPanel.frame != layout.characterFrame {
            characterPanel.setFrame(layout.characterFrame, display: true)
        }
        controlsPanel.setFrame(layout.controlsFrame, display: controlsPanel.isVisible)
    }

    func recoverLayoutAfterDisplayChange() {
        guard isOperational, !visibleFramesProvider().isEmpty else { return }
        let oldOrigin = characterPanel.frame.origin
        moveCharacter(to: characterPanel.frame, persist: false)
        if characterPanel.frame.origin != oldOrigin {
            session.saveCharacterOrigin(
                x: characterPanel.frame.minX,
                y: characterPanel.frame.minY
            )
        }
        refreshOcclusion()
    }

    private var currentVisibleFrames: [NSRect] {
        let frames = visibleFramesProvider()
        return frames.isEmpty ? [currentFallbackVisibleFrame] : frames
    }

    private var currentFallbackVisibleFrame: NSRect {
        fallbackVisibleFrameProvider()
    }

    private func configureHost() {
        guard let host, isOperational else { return }
        let configuration = CharacterConfiguration(
            avatar: requestedAvatar ?? currentPreferences.avatar,
            reduceMotion: preferredReduceMotion,
            maximumPixelRatio: 1.5
        )
        let generation = configurationSubmissions.issue()
        Task { @MainActor [weak self, weak host] in
            guard let self,
                  self.configurationSubmissions.isCurrent(generation),
                  self.isOperational else { return }
            await host?.commandBridge.configure(configuration)
        }
    }

    private var preferredReduceMotion: Bool {
        CharacterReduceMotionPolicy.isEnabled(
            system: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            user: preferencesController.prefersReducedMotion
        )
    }

    private func configurationApplied(_ configuration: CharacterConfiguration) {
        guard isOperational, requestedAvatar == configuration.avatar else { return }
        requestedAvatar = nil
        preferencesController.update { $0.avatar = configuration.avatar }
    }

    private func configurationRejected(
        _ configuration: CharacterConfiguration,
        rejection: CharacterCommandRejection
    ) {
        guard isOperational,
              case let .avatarConfigurationFailed(_, retainedActiveAvatar) = rejection,
              requestedAvatar == configuration.avatar else { return }
        let shouldRestoreDurableAvatar = CharacterAvatarSelectionPolicy
            .shouldRestoreDurableAvatar(
                rejected: configuration.avatar,
                requested: requestedAvatar,
                retainedActiveAvatar: retainedActiveAvatar
            )
        requestedAvatar = nil
        if shouldRestoreDurableAvatar {
            configureHost()
        }
    }

    private func presentHostState(_ state: CharacterWebViewState) {
        guard isOperational else { return }
        switch state {
        case .loading:
            rendererReady = false
            behaviorCoordinator.setRendererFailed(false)
            surfaceView.showLoading()
        case .ready:
            rendererReady = true
            behaviorCoordinator.setRendererFailed(false)
            guard let webView = host?.webView else {
                rendererReady = false
                surfaceView.showFallback(canRetry: true)
                updatePointerPolling()
                return
            }
            surfaceView.showRenderer(webView)
        case .nativeFallback:
            rendererReady = false
            behaviorCoordinator.setRendererFailed(true)
            surfaceView.showFallback(canRetry: true)
        case .disposed:
            rendererReady = false
            surfaceView.showFallback(canRetry: false)
        }
        updatePointerPolling()
    }

    private func retryRenderer() {
        guard let host, isOperational else { return }
        surfaceView.showLoading()
        host.retry()
    }

    private func handleCharacterSettingsAction(_ action: CharacterSettingsAction) {
        guard isOperational else { return }
        switch action {
        case let .selectAvatar(avatar):
            guard avatar != (requestedAvatar ?? currentPreferences.avatar) else { return }
            requestedAvatar = avatar
            configureHost()
        case let .react(reaction):
            behaviorCoordinator.react(reaction)
        case .retryRenderer:
            retryRenderer()
        }
    }

    private func connectBehaviorCoordinator() {
        behaviorCoordinator.onIntent = { [weak self] intent in
            guard let self, self.isOperational else { return }
            currentAttentionMode = intent.attention
            if intent.attention != .cursor {
                publishAttentionTarget(
                    CharacterAttentionTarget(x: 0, y: 0, active: false)
                )
            }
            let generation = intentSubmissions.issue()
            Task { @MainActor [weak self, weak host] in
                guard let self,
                      self.intentSubmissions.isCurrent(generation),
                      self.isOperational else { return }
                await host?.commandBridge.setIntent(intent)
            }
        }
        behaviorCoordinator.onReaction = { [weak self] reaction in
            guard let self, self.isOperational else { return }
            let generation = reactionSubmissions.issue()
            Task { @MainActor [weak self, weak host] in
                guard let self,
                      self.reactionSubmissions.isCurrent(generation),
                      self.isOperational else { return }
                await host?.commandBridge.react(reaction)
            }
        }
        behaviorCoordinator.onSpeech = { [weak self] directive in
            self?.applySpeech(directive)
        }
    }

    private func observeSession() {
        sessionCancellable = session.objectWillChange.sink { [weak self] _ in
            guard let self, !self.sessionUpdateScheduled else { return }
            self.sessionUpdateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.sessionUpdateScheduled = false
                guard self.isOperational else { return }
                self.behaviorCoordinator.update(snapshot: self.session.characterSourceSnapshot)
            }
        }
    }

    private func answer(
        _ request: PendingServerRequest,
        with answer: ServerRequestAnswer
    ) {
        Task { @MainActor [weak self] in
            guard let self, self.isOperational else { return }
            guard await session.answer(request, with: answer), self.isOperational else { return }
            behaviorCoordinator.update(snapshot: session.characterSourceSnapshot)
            if let reaction = answer.characterReaction {
                behaviorCoordinator.react(reaction)
            }
        }
    }

    private func applySpeech(_ directive: CharacterSpeechDirective) {
        switch directive {
        case .none:
            break
        case let .present(bubble):
            currentSpeechBubble = bubble
            refreshSpeechVisibility()
        case .dismiss:
            currentSpeechBubble = nil
            surfaceView.dismissBubble()
        }
    }

    private func refreshSpeechVisibility() {
        guard let bubble = currentSpeechBubble, shouldShow(bubble) else {
            surfaceView.dismissBubble()
            return
        }
        surfaceView.showBubble(bubble)
    }

    private func shouldShow(_ bubble: CharacterSpeechBubble) -> Bool {
        CharacterSpeechVisibilityPolicy.shouldShow(
            bubble,
            showsResponsePreviews: currentPreferences.showsResponsePreviews,
            showsNonActionableBubbles: currentPreferences.showsNonActionableBubbles,
            quietMode: preferencesController.isQuietModeActive()
        )
    }

    private func openControls(for target: CharacterSpeechTarget) {
        guard isOperational else { return }
        preferencesController.update { $0.controlsHidden = false }
        applyControlsVisibility(hidden: false, activate: true)
        navigationController.navigate(to: target)
    }

    private func installEnvironmentObservers() {
        let center = NotificationCenter.default
        notificationTokens.append(
            center.addObserver(
                forName: NSWindow.didChangeOcclusionStateNotification,
                object: characterPanel,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.refreshOcclusion() }
            }
        )
        notificationTokens.append(
            center.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in self?.recoverLayoutAfterDisplayChange() }
            }
        )

        let workspaceCenter = NSWorkspace.shared.notificationCenter
        observeWorkspace(NSWorkspace.screensDidSleepNotification, center: workspaceCenter) {
            $0.handleScreenSleep()
        }
        observeWorkspace(NSWorkspace.screensDidWakeNotification, center: workspaceCenter) {
            $0.handleScreenWake()
        }
        observeWorkspace(NSWorkspace.sessionDidResignActiveNotification, center: workspaceCenter) {
            $0.handleSessionResignActive()
        }
        observeWorkspace(NSWorkspace.sessionDidBecomeActiveNotification, center: workspaceCenter) {
            $0.handleSessionBecomeActive()
        }
        observeWorkspace(NSWorkspace.activeSpaceDidChangeNotification, center: workspaceCenter) {
            $0.refreshOcclusion()
        }
        observeWorkspace(
            NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            center: workspaceCenter
        ) {
            $0.effectiveReduceMotion = $0.preferredReduceMotion
            $0.configureHost()
        }
    }

    private func observeWorkspace(
        _ name: Notification.Name,
        center: NotificationCenter,
        action: @escaping @MainActor (CompanionWindowController) -> Void
    ) {
        notificationTokens.append(
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.isOperational else { return }
                    action(self)
                }
            }
        )
    }

    private func removeEnvironmentObservers() {
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        notificationTokens.removeAll()
    }

    private func handleScreenSleep() {
        guard isOperational else { return }
        renderEnvironment.screenAwake = false
        publishRenderVisibility()
    }

    func handleScreenWake(at date: Date = Date()) {
        guard isOperational else { return }
        renderEnvironment.screenAwake = true
        refreshEphemeralState(at: date)
        recoverLayoutAfterDisplayChange()
        if visibleFramesProvider().isEmpty {
            refreshOcclusion()
        }
    }

    private func handleSessionResignActive() {
        guard isOperational else { return }
        renderEnvironment.userSessionActive = false
        publishRenderVisibility()
    }

    private func handleSessionBecomeActive(at date: Date = Date()) {
        guard isOperational else { return }
        renderEnvironment.userSessionActive = true
        refreshEphemeralState(at: date)
        recoverLayoutAfterDisplayChange()
        if visibleFramesProvider().isEmpty {
            refreshOcclusion()
        }
    }

    private func refreshOcclusion() {
        guard isOperational else { return }
        renderEnvironment.panelOrdered = characterPanel.isVisible
        renderEnvironment.occlusionVisible = characterPanel.occlusionState.contains(.visible)
        publishRenderVisibility()
    }

    private func publishRenderVisibility() {
        guard isOperational else { return }
        let visibilityChange = visibilityTracker.update(renderEnvironment)
        updatePointerPolling()
        guard let visible = visibilityChange, let host else { return }
        let generation = visibilitySubmissions.issue()
        Task { @MainActor [weak self, weak host] in
            guard let self,
                  self.visibilitySubmissions.isCurrent(generation),
                  self.isOperational else { return }
            await host?.commandBridge.setVisibility(visible)
        }
    }

    private func updatePointerPolling() {
        let shouldPoll = renderEnvironment.shouldRender
            && rendererReady
            && isOperational
        if shouldPoll {
            startPointerPolling()
        } else {
            stopPointerPolling()
        }
    }

    private func startPointerPolling() {
        guard pointerPollingTask == nil else { return }
        pointerPollingGeneration &+= 1
        let generation = pointerPollingGeneration
        pointerPollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard self?.canPollPointer(generation: generation) == true else { return }
                self?.samplePointer()
                do {
                    try await Task.sleep(for: .seconds(1.0 / 15.0))
                } catch {
                    return
                }
            }
        }
    }

    private func canPollPointer(generation: Int) -> Bool {
        generation == pointerPollingGeneration
            && renderEnvironment.shouldRender
            && rendererReady
            && isOperational
    }

    private func stopPointerPolling() {
        pointerPollingGeneration &+= 1
        pointerPollingTask?.cancel()
        pointerPollingTask = nil
        let reset = pointerInteraction.update(
            mouseLocation: .zero,
            characterFrame: characterPanel.frame,
            timestamp: ProcessInfo.processInfo.systemUptime,
            isPressed: false,
            isActive: false
        )
        publishAttentionTarget(reset.attention)
    }

    private func samplePointer() {
        let result = pointerInteraction.update(
            mouseLocation: NSEvent.mouseLocation,
            characterFrame: characterPanel.frame,
            timestamp: ProcessInfo.processInfo.systemUptime,
            isPressed: NSEvent.pressedMouseButtons != 0
                || preferencesController.isClickThrough,
            isActive: true
        )
        let attention = currentAttentionMode == .cursor
            ? result.attention
            : CharacterAttentionTarget(x: 0, y: 0, active: false)
        publishAttentionTarget(attention)
        if result.didPet, !preferencesController.isClickThrough {
            behaviorCoordinator.react(.pet)
        }
    }

    private func publishAttentionTarget(_ target: CharacterAttentionTarget) {
        guard target != lastAttentionTarget else { return }
        lastAttentionTarget = target
        guard let host else { return }
        let generation = attentionSubmissions.issue()
        Task { @MainActor [weak self, weak host] in
            guard let self,
                  self.attentionSubmissions.isCurrent(generation),
                  self.isOperational else { return }
            await host?.commandBridge.setAttentionTarget(target)
        }
    }

    private func scheduleEphemeralExpiry(now: Date) {
        cancelEphemeralExpiry()
        let deadlines = [
            preferencesController.quietModeUntil,
            preferencesController.clickThroughUntil,
        ].compactMap { $0 }
        guard let deadline = deadlines.min() else { return }

        ephemeralExpiryGeneration &+= 1
        let generation = ephemeralExpiryGeneration
        let delay = max(0, deadline.timeIntervalSince(now))
        ephemeralExpiryTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard let self,
                  generation == self.ephemeralExpiryGeneration,
                  self.isOperational else { return }
            self.refreshEphemeralState()
        }
    }

    private func cancelEphemeralExpiry() {
        ephemeralExpiryGeneration &+= 1
        ephemeralExpiryTask?.cancel()
        ephemeralExpiryTask = nil
    }
}

@MainActor
private final class CharacterSurfaceView: NSView {
    var onDrag: ((NSRect) -> Void)?
    var onDragEnded: ((NSRect) -> Void)?
    var onClick: (() -> Void)?
    var onPress: (() -> Void)?
    var onRetry: (() -> Void)? {
        didSet { fallbackView.onRetry = onRetry }
    }
    var onBubbleClick: ((CharacterSpeechTarget) -> Void)? {
        didSet { bubbleView.onClick = onBubbleClick }
    }

    var isInteractionEnabled: Bool {
        get { interactionView.isInteractionEnabled }
        set { interactionView.isInteractionEnabled = newValue }
    }

    private let interactionView = CharacterInteractionView()
    private let fallbackView = NativeCharacterFallbackView()
    private let bubbleView = CharacterBubbleView()
    private weak var rendererView: NSView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizesSubviews = true
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        interactionView.onDrag = { [weak self] in self?.onDrag?($0) }
        interactionView.onDragEnded = { [weak self] in self?.onDragEnded?($0) }
        interactionView.onClick = { [weak self] in self?.onClick?() }
        interactionView.onPress = { [weak self] in self?.onPress?() }
        bubbleView.onPress = { [weak self] in self?.onPress?() }

        addFillingSubview(interactionView)
        addFillingSubview(fallbackView)
        bubbleView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bubbleView)
        NSLayoutConstraint.activate([
            bubbleView.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 8),
            bubbleView.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
            bubbleView.centerXAnchor.constraint(equalTo: centerXAnchor),
            bubbleView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            bubbleView.widthAnchor.constraint(lessThanOrEqualToConstant: 224),
        ])
        bubbleView.isHidden = true
    }

    required init?(coder: NSCoder) {
        nil
    }

    func showLoading() {
        removeRenderer()
        fallbackView.setLoading()
        fallbackView.isHidden = false
    }

    func showFallback(canRetry: Bool) {
        removeRenderer()
        fallbackView.setUnavailable(canRetry: canRetry)
        fallbackView.isHidden = false
    }

    func showRenderer(_ view: NSView) {
        removeRenderer()
        rendererView = view
        addFillingSubview(view, positioned: .below, relativeTo: interactionView)
        fallbackView.isHidden = true
    }

    func showBubble(_ bubble: CharacterSpeechBubble) {
        bubbleView.present(bubble)
        bubbleView.isHidden = false
    }

    func dismissBubble() {
        bubbleView.isHidden = true
    }

    private func removeRenderer() {
        rendererView?.removeFromSuperview()
        rendererView = nil
    }

    private func addFillingSubview(
        _ view: NSView,
        positioned: NSWindow.OrderingMode = .above,
        relativeTo otherView: NSView? = nil
    ) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view, positioned: positioned, relativeTo: otherView)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
}

@MainActor
private final class CharacterBubbleView: NSVisualEffectView {
    var onClick: ((CharacterSpeechTarget) -> Void)?
    var onPress: (() -> Void)? {
        didSet { button.onPress = onPress }
    }

    private let label = NSTextField(wrappingLabelWithString: "")
    private let button = CharacterPressButton()
    private var target: CharacterSpeechTarget?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.masksToBounds = true

        label.alignment = .center
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.maximumNumberOfLines = 5
        label.translatesAutoresizingMaskIntoConstraints = false

        button.isBordered = false
        button.title = ""
        button.target = self
        button.action = #selector(clicked)
        button.translatesAutoresizingMaskIntoConstraints = false

        addSubview(label)
        addSubview(button)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            button.leadingAnchor.constraint(equalTo: leadingAnchor),
            button.trailingAnchor.constraint(equalTo: trailingAnchor),
            button.topAnchor.constraint(equalTo: topAnchor),
            button.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityLabel("Character speech bubble")
    }

    required init?(coder: NSCoder) {
        nil
    }

    func present(_ bubble: CharacterSpeechBubble) {
        target = bubble.target
        label.stringValue = bubble.text
        button.setAccessibilityLabel(bubble.text)
    }

    @objc private func clicked() {
        guard let target else { return }
        onClick?(target)
    }
}

@MainActor
final class CharacterPressButton: NSButton {
    var onPress: (() -> Void)?

    func notifyPress() {
        onPress?()
    }

    override func mouseDown(with event: NSEvent) {
        notifyPress()
        super.mouseDown(with: event)
    }
}

@MainActor
final class CharacterInteractionView: NSView {
    var onDrag: ((NSRect) -> Void)?
    var onDragEnded: ((NSRect) -> Void)?
    var onClick: (() -> Void)?
    var onPress: (() -> Void)?
    var isInteractionEnabled = true

    private var gesture = CharacterDragGesture()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Desktop Pet character")
        setAccessibilityHelp("Press to show or hide Desktop Pet controls.")
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func accessibilityPerformPress() -> Bool {
        guard isInteractionEnabled else { return false }
        onPress?()
        onClick?()
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractionEnabled, let window else { return }
        onPress?()
        gesture.begin(at: NSEvent.mouseLocation, frame: window.frame)
    }

    override func mouseDragged(with event: NSEvent) {
        guard isInteractionEnabled,
              let frame = gesture.update(to: NSEvent.mouseLocation) else { return }
        onDrag?(frame)
    }

    override func mouseUp(with event: NSEvent) {
        guard isInteractionEnabled else { return }
        switch gesture.end(at: NSEvent.mouseLocation) {
        case .click:
            onClick?()
        case let .dragged(frame):
            onDragEnded?(frame)
        }
    }
}

@MainActor
private final class NativeCharacterFallbackView: NSView {
    var onRetry: (() -> Void)?

    private let iconView = NSImageView()
    private let statusLabel = NSTextField(labelWithString: "Waking up…")
    private let retryButton = NSButton(title: "Retry", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        iconView.image = NSImage(
            systemSymbolName: "pawprint.fill",
            accessibilityDescription: "Desktop Pet character"
        )
        iconView.contentTintColor = .systemPurple
        iconView.imageScaling = .scaleProportionallyUpOrDown

        statusLabel.alignment = .center
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.maximumNumberOfLines = 2

        retryButton.bezelStyle = .rounded
        retryButton.target = self
        retryButton.action = #selector(retry)
        retryButton.setAccessibilityLabel("Retry character renderer")

        let stack = NSStackView(views: [iconView, statusLabel, retryButton])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        NSLayoutConstraint.activate([
            iconView.widthAnchor.constraint(equalToConstant: 72),
            iconView.heightAnchor.constraint(equalToConstant: 72),
            statusLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 190),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setLoading()
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !retryButton.isHidden else { return nil }
        let buttonPoint = retryButton.convert(point, from: self)
        guard retryButton.bounds.contains(buttonPoint) else { return nil }
        return retryButton.hitTest(buttonPoint)
    }

    func setLoading() {
        statusLabel.stringValue = "Waking up…"
        statusLabel.setAccessibilityLabel("Character renderer is loading")
        retryButton.isHidden = true
    }

    func setUnavailable(canRetry: Bool) {
        statusLabel.stringValue = "Character renderer unavailable"
        statusLabel.setAccessibilityLabel("Character renderer unavailable")
        retryButton.isHidden = !canRetry
    }

    @objc private func retry() {
        onRetry?()
    }
}
