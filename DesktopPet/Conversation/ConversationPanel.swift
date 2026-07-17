import AppKit
import Combine
import SwiftUI

@MainActor
protocol CharacterConversationControlling: AnyObject {
    func activateFromCharacter()
    func setAnchor(characterFrame: NSRect, visibleFrame: NSRect)
    func dispose()
}

@MainActor
final class ConversationPanel: NSPanel {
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
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isMovableByWindowBackground = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class ConversationPanelController: NSObject, CharacterConversationControlling {
    static let contentWidth: CGFloat = 300

    private let session: PetSession
    private let model: ConversationSurfaceModel
    private let characterSettings: CharacterSettingsModel
    private let activationHandler: @MainActor () -> Void
    private let accessibilityObserver: ConversationAccessibilityObserver
    private var hostingController: NSHostingController<ConversationSurfaceView>!
    private weak var editor: NSTextView?
    private var characterFrame: NSRect?
    private var visibleFrame: NSRect?
    private var cancellables: Set<AnyCancellable> = []
    private var presentedState: ConversationSurfaceState = .hidden
    private var isChangingPresentation = false
    private var refitScheduled = false
    private var disposed = false

    private(set) var panel: ConversationPanel
    private(set) var connectorSide: CharacterConversationSide = .above

    init(
        session: PetSession,
        model: ConversationSurfaceModel,
        characterSettings: CharacterSettingsModel,
        announcer: any ConversationAccessibilityAnnouncing =
            AppKitConversationAccessibilityAnnouncer(),
        activationHandler: @escaping @MainActor () -> Void = {
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
    ) {
        self.session = session
        self.model = model
        self.characterSettings = characterSettings
        self.activationHandler = activationHandler
        accessibilityObserver = ConversationAccessibilityObserver(
            model: model,
            announcer: announcer
        )
        panel = ConversationPanel(
            contentRect: NSRect(
                origin: .zero,
                size: NSSize(width: Self.contentWidth, height: 1)
            ),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        super.init()

        configurePanel()
        hostingController = NSHostingController(rootView: makeRootView())
        panel.contentViewController = hostingController
        hostingController.view.layoutSubtreeIfNeeded()
        observeState()
        refitAndReanchor()
        applySurfaceState(model.surfaceState)
    }

    func activateFromCharacter() {
        guard !disposed else { return }
        activationHandler()
        model.activate()
        if model.surfaceState == .composing {
            presentComposingAndFocus()
        } else {
            applySurfaceState(model.surfaceState)
        }
    }

    func setAnchor(characterFrame: NSRect, visibleFrame: NSRect) {
        guard !disposed else { return }
        self.characterFrame = characterFrame
        self.visibleFrame = visibleFrame
        refitAndReanchor()
    }

    func collapseComposition() {
        guard !disposed else { return }
        panel.orderOut(nil)
        model.collapse()
        applySurfaceState(model.surfaceState)
    }

    func submitComposition() async {
        guard
            !disposed,
            let action = model.eligibleAction,
            !session.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return }
        let attentionRevision = model.attentionRevision
        model.beginSubmission()
        applySurfaceState(.passive)

        switch action {
        case .send:
            await session.send()
        case .steer:
            await session.steer()
        }

        guard
            !disposed,
            !session.composerText.isEmpty,
            model.eligibleAction != nil,
            model.attentionRevision == attentionRevision
        else { return }
        model.activate()
        presentComposingAndFocus()
    }

    func stopComposition() async {
        guard !disposed else { return }
        await session.stop()
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        cancellables.removeAll()
        accessibilityObserver.dispose()
        model.dispose()
        panel.delegate = nil
        panel.orderOut(nil)
        editor = nil
    }

    private func configurePanel() {
        panel.delegate = self
        panel.ignoresMouseEvents = true
    }

    private func observeState() {
        model.$surfaceState
            .dropFirst()
            .sink { [weak self] state in
                self?.applySurfaceState(state)
            }
            .store(in: &cancellables)

        model.$displayMessages
            .dropFirst()
            .sink { [weak self] _ in
                self?.scheduleRefit()
            }
            .store(in: &cancellables)

        model.$eligibleAction
            .dropFirst()
            .sink { [weak self] _ in
                self?.scheduleRefit()
            }
            .store(in: &cancellables)

        session.$composerText
            .dropFirst()
            .sink { [weak self] _ in
                self?.scheduleRefit()
            }
            .store(in: &cancellables)

        characterSettings.$state
            .dropFirst()
            .sink { [weak self] _ in
                self?.scheduleRefit()
            }
            .store(in: &cancellables)
    }

    private func applySurfaceState(_ state: ConversationSurfaceState) {
        guard !disposed, !isChangingPresentation else { return }
        isChangingPresentation = true
        defer { isChangingPresentation = false }
        let previous = presentedState
        presentedState = state

        switch state {
        case .hidden:
            panel.orderOut(nil)
            panel.makeFirstResponder(nil)
            panel.ignoresMouseEvents = true
        case .passive:
            if previous == .composing || panel.isKeyWindow {
                panel.orderOut(nil)
                panel.makeFirstResponder(nil)
            }
            panel.ignoresMouseEvents = true
            refitAndReanchor()
            panel.orderFrontRegardless()
        case .composing:
            panel.ignoresMouseEvents = false
            refitAndReanchor()
            panel.orderFrontRegardless()
        }
    }

    private func presentComposingAndFocus() {
        guard !disposed else { return }
        presentedState = .composing
        panel.ignoresMouseEvents = false
        refitAndReanchor()
        hostingController.view.layoutSubtreeIfNeeded()
        panel.makeKeyAndOrderFront(nil)
        focusEditor()
    }

    private func focusEditor() {
        if let editor = editor ?? findEditor(in: hostingController.view) {
            self.editor = editor
            if panel.makeFirstResponder(editor) {
                return
            }
        }
        scheduleRefit(focusWhenReady: true)
    }

    private func findEditor(in view: NSView) -> NSTextView? {
        if let editor = view as? NSTextView {
            return editor
        }
        for subview in view.subviews {
            if let editor = findEditor(in: subview) {
                return editor
            }
        }
        return nil
    }

    private func scheduleRefit(focusWhenReady: Bool = false) {
        guard !disposed else { return }
        if
            focusWhenReady,
            let editor = editor ?? findEditor(in: hostingController.view)
        {
            self.editor = editor
            panel.makeFirstResponder(editor)
            return
        }
        guard !refitScheduled else { return }
        refitScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.disposed else { return }
            self.refitScheduled = false
            self.refitAndReanchor()
            if
                focusWhenReady,
                let editor = self.editor ?? self.findEditor(in: self.hostingController.view)
            {
                self.editor = editor
                self.panel.makeFirstResponder(editor)
            }
        }
    }

    private func refitAndReanchor() {
        guard !disposed, hostingController != nil else { return }
        hostingController.view.layoutSubtreeIfNeeded()
        var size = fittingSize()
        if let characterFrame, let visibleFrame {
            let placement = CharacterPlacement.conversationPlacement(
                surfaceSize: size,
                characterFrame: characterFrame,
                visibleFrame: visibleFrame
            )
            if placement.side != connectorSide {
                connectorSide = placement.side
                hostingController.rootView = makeRootView()
                hostingController.view.layoutSubtreeIfNeeded()
                size = fittingSize()
            }
            let resolved = CharacterPlacement.conversationPlacement(
                surfaceSize: size,
                characterFrame: characterFrame,
                visibleFrame: visibleFrame
            )
            panel.setFrame(resolved.frame, display: panel.isVisible)
            return
        }
        panel.setContentSize(size)
    }

    private func fittingSize() -> NSSize {
        let fitting = hostingController.sizeThatFits(
            in: NSSize(width: Self.contentWidth, height: 2_000)
        )
        return NSSize(
            width: Self.contentWidth,
            height: max(1, ceil(fitting.height))
        )
    }

    private func makeRootView() -> ConversationSurfaceView {
        ConversationSurfaceView(
            session: session,
            model: model,
            characterSettings: characterSettings,
            side: connectorSide,
            onSubmit: { [weak self] in
                guard let self else { return }
                Task { @MainActor in await self.submitComposition() }
            },
            onStop: { [weak self] in
                guard let self else { return }
                Task { @MainActor in await self.stopComposition() }
            },
            onCollapse: { [weak self] in
                self?.collapseComposition()
            },
            onRefit: { [weak self] in
                self?.scheduleRefit()
            },
            onEditorReady: { [weak self] editor in
                self?.editor = editor
            }
        )
    }
}

extension ConversationPanelController: NSWindowDelegate {
    func windowDidResignKey(_ notification: Notification) {
        guard
            !disposed,
            !isChangingPresentation,
            presentedState == .composing
        else { return }
        collapseComposition()
    }
}
