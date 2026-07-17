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
    private let visibleFramesProvider: @MainActor () -> [NSRect]
    private let fallbackVisibleFrameProvider: @MainActor () -> NSRect

    private var preferencesCancellable: AnyCancellable?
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
                preferencesController: preferencesController
            ) { [weak self] hidden in
                self?.applyControlsVisibility(hidden: hidden, activate: false)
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
        surfaceView.onRetry = { [weak self] in
            self?.retryRenderer()
        }

        if let host {
            host.onStateChange = { [weak self] state in
                self?.presentHostState(state)
            }
            presentHostState(host.state)
            configureHost()
        } else {
            surfaceView.showFallback(canRetry: false)
        }

        observePreferences()
        installEnvironmentObservers()
    }

    func show() {
        guard !isShuttingDown else { return }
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
        guard !isShuttingDown else { return }
        let shouldHide = !preferencesController.preferences.controlsHidden
        preferencesController.update { $0.controlsHidden = shouldHide }
        applyControlsVisibility(hidden: shouldHide, activate: !shouldHide)
    }

    func shutdown() async {
        guard !didShutdown, !isShuttingDown else { return }
        isShuttingDown = true
        renderEnvironment.terminating = true
        surfaceView.isInteractionEnabled = false
        removeEnvironmentObservers()
        preferencesCancellable?.cancel()
        preferencesCancellable = nil

        if let host {
            await host.commandBridge.setVisibility(false)
            await host.dispose()
        }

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

    private func apply(preferences: PetPreferences) {
        guard !isShuttingDown else { return }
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
        applyControlsVisibility(hidden: preferences.controlsHidden, activate: false)
    }

    private func applyControlsVisibility(hidden: Bool, activate: Bool) {
        guard !isShuttingDown else { return }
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
        guard !isShuttingDown else { return }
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

    private func recoverLayoutAfterDisplayChange() {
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
        guard let host, !isShuttingDown else { return }
        let configuration = CharacterConfiguration(
            avatar: currentPreferences.avatar,
            reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            maximumPixelRatio: 1.5
        )
        Task { @MainActor [weak host] in
            await host?.commandBridge.configure(configuration)
        }
    }

    private func presentHostState(_ state: CharacterWebViewState) {
        guard !isShuttingDown else { return }
        switch state {
        case .loading:
            surfaceView.showLoading()
        case .ready:
            guard let webView = host?.webView else {
                surfaceView.showFallback(canRetry: true)
                return
            }
            surfaceView.showRenderer(webView)
        case .nativeFallback:
            surfaceView.showFallback(canRetry: true)
        case .disposed:
            surfaceView.showFallback(canRetry: false)
        }
    }

    private func retryRenderer() {
        guard let host, !isShuttingDown else { return }
        surfaceView.showLoading()
        host.retry()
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
            $0.renderEnvironment.screenAwake = false
            $0.publishRenderVisibility()
        }
        observeWorkspace(NSWorkspace.screensDidWakeNotification, center: workspaceCenter) {
            $0.renderEnvironment.screenAwake = true
            $0.recoverLayoutAfterDisplayChange()
        }
        observeWorkspace(NSWorkspace.sessionDidResignActiveNotification, center: workspaceCenter) {
            $0.renderEnvironment.userSessionActive = false
            $0.publishRenderVisibility()
        }
        observeWorkspace(NSWorkspace.sessionDidBecomeActiveNotification, center: workspaceCenter) {
            $0.renderEnvironment.userSessionActive = true
            $0.recoverLayoutAfterDisplayChange()
        }
        observeWorkspace(NSWorkspace.activeSpaceDidChangeNotification, center: workspaceCenter) {
            $0.refreshOcclusion()
        }
        observeWorkspace(
            NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            center: workspaceCenter
        ) {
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
                    guard let self else { return }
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

    private func refreshOcclusion() {
        guard !isShuttingDown else { return }
        renderEnvironment.panelOrdered = characterPanel.isVisible
        renderEnvironment.occlusionVisible = characterPanel.occlusionState.contains(.visible)
        publishRenderVisibility()
    }

    private func publishRenderVisibility() {
        guard let visible = visibilityTracker.update(renderEnvironment), let host else { return }
        Task { @MainActor [weak host] in
            await host?.commandBridge.setVisibility(visible)
        }
    }
}

@MainActor
private final class CharacterSurfaceView: NSView {
    var onDrag: ((NSRect) -> Void)?
    var onDragEnded: ((NSRect) -> Void)?
    var onClick: (() -> Void)?
    var onRetry: (() -> Void)? {
        didSet { fallbackView.onRetry = onRetry }
    }

    var isInteractionEnabled: Bool {
        get { interactionView.isInteractionEnabled }
        set { interactionView.isInteractionEnabled = newValue }
    }

    private let interactionView = CharacterInteractionView()
    private let fallbackView = NativeCharacterFallbackView()
    private weak var rendererView: NSView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizesSubviews = true
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        interactionView.onDrag = { [weak self] in self?.onDrag?($0) }
        interactionView.onDragEnded = { [weak self] in self?.onDragEnded?($0) }
        interactionView.onClick = { [weak self] in self?.onClick?() }

        addFillingSubview(interactionView)
        addFillingSubview(fallbackView)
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
private final class CharacterInteractionView: NSView {
    var onDrag: ((NSRect) -> Void)?
    var onDragEnded: ((NSRect) -> Void)?
    var onClick: (() -> Void)?
    var isInteractionEnabled = true

    private var gesture = CharacterDragGesture()

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard isInteractionEnabled, let window else { return }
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
        retryButton.isHidden = true
    }

    func setUnavailable(canRetry: Bool) {
        statusLabel.stringValue = "Character renderer unavailable"
        retryButton.isHidden = !canRetry
    }

    @objc private func retry() {
        onRetry?()
    }
}
