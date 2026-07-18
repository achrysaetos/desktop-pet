import AppKit
import Combine
import SwiftUI

@MainActor
protocol CharacterConversationControlling: AnyObject {
    func activateFromCharacter()
    func collapse()
    func setAnchor(characterFrame: NSRect, visibleFrame: NSRect)
    func dispose()
}

@MainActor
final class ConversationPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override init(
        contentRect: NSRect,
        styleMask style: NSWindow.StyleMask,
        backing backingStoreType: NSWindow.BackingStoreType,
        defer flag: Bool
    ) {
        super.init(
            contentRect: contentRect,
            styleMask: style,
            backing: backingStoreType,
            defer: flag
        )
        level = .floating
        isOpaque = false
        backgroundColor = .clear
    }
}

@MainActor
final class ConversationPanelController: NSObject, CharacterConversationControlling {
    static let preferredWidth: CGFloat = 300
    static let maximumHeight: CGFloat = 420

    private let session: PetSession
    private let model: ConversationSurfaceModel
    private let accessibilityAnnouncer: any ConversationAccessibilityAnnouncing
    private let panelState = ConversationPanelViewState()
    private var accessibilityAnnouncementTracker =
        ConversationAccessibilityAnnouncementTracker()

    private var panel: ConversationPanel!
    private var hostingController: NSHostingController<ConversationSurfaceView>!
    private var anchor: (characterFrame: NSRect, visibleFrame: NSRect)?
    private var cancellables: Set<AnyCancellable> = []
    private var submissionTask: Task<Void, Never>?
    private var disposed = false

    init(
        session: PetSession,
        accessibilityAnnouncer: any ConversationAccessibilityAnnouncing =
            SystemConversationAccessibilityAnnouncer()
    ) {
        self.session = session
        self.accessibilityAnnouncer = accessibilityAnnouncer
        model = ConversationSurfaceModel()
        super.init()

        configurePanel()
        observeState()
        model.consume(session.presentationState, responseText: { [weak session] in
            session?.responseText ?? ""
        })
        updatePanelPresentation()
    }

    func activateFromCharacter() {
        guard !disposed, session.presentationState.pendingAttentionRequests.isEmpty else {
            return
        }
        model.activate()
        panelState.focusRequest &+= 1
        updatePanelPresentation()
        NSApplication.shared.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        refitAndPosition()

        DispatchQueue.main.async { [weak self] in
            guard let self, !self.disposed, self.model.state == .composing else { return }
            self.panelState.focusRequest &+= 1
            self.refitAndPosition()
            self.panel.makeKeyAndOrderFront(nil)
        }
    }

    func collapse() {
        guard !disposed else { return }
        panel.makeFirstResponder(nil)
        if panel.isKeyWindow {
            panel.resignKey()
        }
        model.collapse()
        updatePanelPresentation()
    }

    func setAnchor(characterFrame: NSRect, visibleFrame: NSRect) {
        guard !disposed else { return }
        anchor = (characterFrame, visibleFrame)
        refitAndPosition()
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        submissionTask?.cancel()
        submissionTask = nil
        cancellables.removeAll()
        model.dispose()
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        hostingController = nil
        panel = nil
    }

    private func configurePanel() {
        panel = ConversationPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.preferredWidth, height: 80),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow

        let rootView = ConversationSurfaceView(
            session: session,
            model: model,
            panelState: panelState,
            onSubmit: { [weak self] action in self?.submit(action) },
            onStop: { [weak self] in self?.stop() },
            onCollapse: { [weak self] in self?.collapse() },
            onContentSizeChange: { [weak self] in
                DispatchQueue.main.async { self?.refitAndPosition() }
            }
        )
        hostingController = NSHostingController(rootView: rootView)
        hostingController.view.wantsLayer = true
        hostingController.view.layer?.backgroundColor = NSColor.clear.cgColor
        panel.contentViewController = hostingController
    }

    private func observeState() {
        session.$presentationState
            .throttle(for: .milliseconds(250), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] presentation in
                guard let self, !self.disposed else { return }
                if !presentation.pendingAttentionRequests.isEmpty {
                    self.collapse()
                }
                self.model.consume(presentation, responseText: { [weak self] in
                    self?.session.responseText ?? ""
                })
            }
            .store(in: &cancellables)

        model.$state
            .combineLatest(model.$messages)
            .sink { [weak self] _, messages in
                guard let self, !self.disposed else { return }
                for message in self.accessibilityAnnouncementTracker
                    .newAnnouncements(in: messages)
                {
                    self.accessibilityAnnouncer.announce(message)
                }
                self.updatePanelPresentation()
            }
            .store(in: &cancellables)

        NotificationCenter.default.publisher(
            for: NSWindow.didResignKeyNotification,
            object: panel
        )
        .sink { [weak self] _ in
            guard self?.model.state == .composing else { return }
            self?.collapse()
        }
        .store(in: &cancellables)

        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in
                guard self?.model.state == .composing else { return }
                self?.collapse()
            }
            .store(in: &cancellables)

        NSWorkspace.shared.notificationCenter.publisher(
            for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        )
        .sink { [weak self] _ in
            guard let self, !self.disposed else { return }
            let rootView = self.hostingController.rootView
            self.hostingController.rootView = rootView
            self.refitAndPosition()
        }
        .store(in: &cancellables)
    }

    private func submit(_ action: ConversationSurfaceAction) {
        guard !disposed else { return }
        let draft = session.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return }

        collapse()
        submissionTask?.cancel()
        submissionTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = switch action {
            case .send:
                await session.send()
            case .steer:
                await session.steer()
            }
            guard !Task.isCancelled, !disposed else { return }
            switch outcome {
            case .accepted, .superseded:
                return
            case .rejected, .failed:
                break
            }
            let draft = session.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !draft.isEmpty {
                activateFromCharacter()
            }
        }
    }

    private func stop() {
        guard !disposed else { return }
        collapse()
        Task { @MainActor [weak self] in
            await self?.session.stop()
        }
    }

    private func updatePanelPresentation() {
        guard !disposed, panel != nil else { return }
        switch model.state {
        case .hidden:
            panel.makeFirstResponder(nil)
            panel.orderOut(nil)
        case .passive:
            panel.ignoresMouseEvents = true
            refitAndPosition()
            panel.orderFrontRegardless()
        case .composing:
            panel.ignoresMouseEvents = false
            refitAndPosition()
            if !panel.isVisible {
                panel.orderFrontRegardless()
            }
        }
    }

    private func refitAndPosition() {
        guard !disposed, panel != nil, hostingController != nil else { return }
        hostingController.view.layoutSubtreeIfNeeded()
        let fitting = hostingController.view.fittingSize
        let size = NSSize(
            width: Self.preferredWidth,
            height: min(max(fitting.height, 44), Self.maximumHeight)
        )

        if let anchor {
            let placement = CharacterPlacement.conversationPlacement(
                surfaceSize: size,
                characterFrame: anchor.characterFrame,
                visibleFrame: anchor.visibleFrame
            )
            panelState.side = placement.side
            panel.setFrame(placement.frame, display: panel.isVisible)
        } else {
            panel.setContentSize(size)
        }
    }
}
