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
final class ConversationPanelRenderSignal: ObservableObject {
    @Published private(set) var revision: UInt64 = 0

    func pulse() {
        revision &+= 1
    }
}

@MainActor
final class ConversationPanelController: NSObject, CharacterConversationControlling {
    static let contentWidth: CGFloat = 300

    private struct SubmissionOperation: Equatable {
        let generation: UInt64
        let action: ConversationSurfaceAction
        let draft: String
        let taskID: String
        let attentionRevision: UInt64
    }

    private final class WeakControllerReference {
        weak var value: ConversationPanelController?

        init(_ value: ConversationPanelController) {
            self.value = value
        }
    }

    private let session: PetSession
    private let model: ConversationSurfaceModel
    private let characterSettings: CharacterSettingsModel
    private let activationHandler: @MainActor () -> Void
    private let focusAttempt: @MainActor (ConversationPanel, NSTextView) -> Bool
    private let deferredFocusScheduler: @MainActor (
        @escaping @MainActor () -> Void
    ) -> Void
    private let accessibilityObserver: ConversationAccessibilityObserver
    private var hostingController: NSHostingController<ConversationSurfaceView>!
    private weak var editor: NSTextView?
    private var characterFrame: NSRect?
    private var visibleFrame: NSRect?
    private var cancellables: Set<AnyCancellable> = []
    private var presentedState: ConversationSurfaceState = .hidden
    private var isChangingPresentation = false
    private var refitScheduled = false
    private var composerLayoutRefitPending = false
    private var focusGeneration: UInt64 = 0
    private var submissionGeneration: UInt64 = 0
    private var activeSubmissionOperation: SubmissionOperation?
    private var actionTasks: [UUID: Task<Void, Never>] = [:]
    private var disposed = false

    private(set) var panel: ConversationPanel
    private(set) var renderSignal = ConversationPanelRenderSignal()
    private(set) var connectorSide: CharacterConversationSide = .above
    private(set) var presentationTransitionRevision: UInt64 = 0
    var activeActionTaskCount: Int { actionTasks.count }

    init(
        session: PetSession,
        model: ConversationSurfaceModel,
        characterSettings: CharacterSettingsModel,
        announcer: any ConversationAccessibilityAnnouncing =
            AppKitConversationAccessibilityAnnouncer(),
        activationHandler: @escaping @MainActor () -> Void = {
            NSApplication.shared.activate(ignoringOtherApps: true)
        },
        focusAttempt: @escaping @MainActor (ConversationPanel, NSTextView) -> Bool = {
            panel,
            editor in
            panel.makeFirstResponder(editor)
        },
        deferredFocusScheduler: @escaping @MainActor (
            @escaping @MainActor () -> Void
        ) -> Void = { action in
            DispatchQueue.main.async(execute: action)
        }
    ) {
        self.session = session
        self.model = model
        self.characterSettings = characterSettings
        self.activationHandler = activationHandler
        self.focusAttempt = focusAttempt
        self.deferredFocusScheduler = deferredFocusScheduler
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
        invalidateSubmissionOperation()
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
        guard !disposed, !isChangingPresentation else { return }
        isChangingPresentation = true
        defer { isChangingPresentation = false }
        invalidateSubmissionOperation()
        invalidatePendingFocus()
        invalidatePendingComposerLayoutRefit()
        panel.orderOut(nil)
        panel.makeFirstResponder(nil)
        model.collapse()
        transitionSurface(to: model.surfaceState, alreadyDeactivated: true)
    }

    func submitComposition() async {
        guard let operation = beginSubmissionOperation() else { return }
        await Self.perform(operation.action, on: session)
        guard !Task.isCancelled else {
            finishCancelledOperation(operation)
            return
        }
        completeSubmissionOperation(operation)
    }

    func submitFromSurface() {
        guard let operation = beginSubmissionOperation() else { return }
        let taskID = UUID()
        let session = session
        let controller = WeakControllerReference(self)
        actionTasks[taskID] = Self.makeSubmissionTask(
            controller: controller,
            session: session,
            operation: operation,
            taskID: taskID
        )
    }

    func stopComposition() async {
        guard !disposed else { return }
        invalidateSubmissionOperation()
        await session.stop()
    }

    func stopFromSurface() {
        guard !disposed else { return }
        invalidateSubmissionOperation()
        let taskID = UUID()
        let session = session
        let controller = WeakControllerReference(self)
        actionTasks[taskID] = Self.makeStopTask(
            controller: controller,
            session: session,
            taskID: taskID
        )
    }

    private static func makeSubmissionTask(
        controller: WeakControllerReference,
        session: PetSession,
        operation: SubmissionOperation,
        taskID: UUID
    ) -> Task<Void, Never> {
        Task { @MainActor [controller, session] in
            await perform(operation.action, on: session)
            guard !Task.isCancelled else { return }
            controller.value?.completeSubmissionOperation(operation)
            controller.value?.actionTasks[taskID] = nil
        }
    }

    private static func makeStopTask(
        controller: WeakControllerReference,
        session: PetSession,
        taskID: UUID
    ) -> Task<Void, Never> {
        Task { @MainActor [controller, session] in
            await session.stop()
            guard !Task.isCancelled else { return }
            controller.value?.actionTasks[taskID] = nil
        }
    }

    private func beginSubmissionOperation() -> SubmissionOperation? {
        guard
            !disposed,
            let action = model.eligibleAction,
            let taskID = session.presentationState.taskID
        else { return nil }
        let draft = session.composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.isEmpty else { return nil }
        invalidateSubmissionOperation()
        submissionGeneration &+= 1
        let operation = SubmissionOperation(
            generation: submissionGeneration,
            action: action,
            draft: draft,
            taskID: taskID,
            attentionRevision: model.attentionRevision
        )
        activeSubmissionOperation = operation
        model.beginSubmission()
        return operation
    }

    private static func perform(
        _ action: ConversationSurfaceAction,
        on session: PetSession
    ) async {
        switch action {
        case .send:
            await session.send()
        case .steer:
            await session.steer()
        }
    }

    private func completeSubmissionOperation(_ operation: SubmissionOperation) {
        guard activeSubmissionOperation == operation else { return }
        activeSubmissionOperation = nil
        guard
            !disposed,
            session.presentationState.taskID == operation.taskID,
            model.attentionRevision == operation.attentionRevision,
            model.eligibleAction == operation.action,
            session.lastError != nil,
            Self.isRestoredDraft(
                session.composerText,
                submittedDraft: operation.draft
            )
        else { return }
        model.activate()
        presentComposingAndFocus()
    }

    private static func isRestoredDraft(
        _ composerText: String,
        submittedDraft: String
    ) -> Bool {
        guard !composerText.isEmpty else { return false }
        return composerText == submittedDraft
            || composerText.hasPrefix(submittedDraft + "\n")
    }

    private func finishCancelledOperation(_ operation: SubmissionOperation) {
        guard activeSubmissionOperation == operation else { return }
        activeSubmissionOperation = nil
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        invalidateSubmissionOperation()
        invalidatePendingFocus()
        invalidatePendingComposerLayoutRefit()
        let tasks = actionTasks.values
        actionTasks.removeAll()
        tasks.forEach { $0.cancel() }
        cancellables.removeAll()
        accessibilityObserver.dispose()
        model.dispose()
        panel.delegate = nil
        panel.orderOut(nil)
        panel.makeFirstResponder(nil)
        editor = nil
        panel.contentViewController = nil
        hostingController = nil
        panel.close()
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

        session.$presentationState
            .dropFirst()
            .sink { [weak self] presentation in
                self?.invalidateSubmissionIfNeeded(for: presentation)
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
        transitionSurface(to: state, alreadyDeactivated: false)
    }

    private func transitionSurface(
        to state: ConversationSurfaceState,
        alreadyDeactivated: Bool
    ) {
        presentationTransitionRevision &+= 1
        let previous = presentedState
        presentedState = state
        if state != .composing {
            invalidatePendingComposerLayoutRefit()
        }

        switch state {
        case .hidden:
            if !alreadyDeactivated {
                deactivatePanel(orderOut: true)
            }
            panel.ignoresMouseEvents = true
        case .passive:
            if !alreadyDeactivated {
                deactivatePanel(orderOut: previous == .composing || panel.isKeyWindow)
            }
            panel.ignoresMouseEvents = true
            refitAndReanchor()
            panel.orderFrontRegardless()
        case .composing:
            if previous != .composing {
                composerLayoutRefitPending = true
            }
            panel.ignoresMouseEvents = false
            refitAndReanchor()
            panel.orderFrontRegardless()
        }
    }

    private func deactivatePanel(orderOut: Bool) {
        invalidatePendingFocus()
        invalidatePendingComposerLayoutRefit()
        if orderOut {
            panel.orderOut(nil)
        }
        panel.makeFirstResponder(nil)
    }

    private func invalidateSubmissionIfNeeded(
        for presentation: PetPresentationState
    ) {
        guard let operation = activeSubmissionOperation else { return }
        guard
            presentation.taskID != operation.taskID
                || Self.hasAttentionBarrier(presentation)
        else { return }
        invalidateSubmissionOperation()
    }

    private func invalidateSubmissionOperation() {
        submissionGeneration &+= 1
        activeSubmissionOperation = nil
    }

    private static func hasAttentionBarrier(_ presentation: PetPresentationState) -> Bool {
        if !presentation.pendingAttentionRequests.isEmpty { return true }
        switch presentation.health {
        case .needsApproval, .needsInput, .needsAttention:
            return true
        default:
            return false
        }
    }

    private func presentComposingAndFocus() {
        guard !disposed else { return }
        presentedState = .composing
        panel.ignoresMouseEvents = false
        refitAndReanchor()
        hostingController.view.layoutSubtreeIfNeeded()
        panel.makeKeyAndOrderFront(nil)
        renderSignal.pulse()
        requestEditorFocus()
    }

    private func requestEditorFocus() {
        focusGeneration &+= 1
        let generation = focusGeneration
        if focusEditor(generation: generation) { return }
        deferredFocusScheduler { [weak self] in
            self?.focusEditor(generation: generation)
        }
    }

    @discardableResult
    private func focusEditor(generation: UInt64) -> Bool {
        guard
            !disposed,
            generation == focusGeneration,
            model.surfaceState == .composing,
            panel.isVisible,
            panel.isKeyWindow,
            let editor = editor ?? findEditor(in: hostingController.view)
        else { return false }
        self.editor = editor
        return focusAttempt(panel, editor)
    }

    private func invalidatePendingFocus() {
        focusGeneration &+= 1
    }

    private func handleEditorReady(_ editor: NSTextView) {
        guard !disposed else { return }
        self.editor = editor
    }

    private func handleComposerLayoutReady() {
        guard
            !disposed,
            composerLayoutRefitPending,
            presentedState == .composing,
            model.surfaceState == .composing
        else { return }
        composerLayoutRefitPending = false
        scheduleRefit()
    }

    private func invalidatePendingComposerLayoutRefit() {
        composerLayoutRefitPending = false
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

    private func scheduleRefit() {
        guard !disposed else { return }
        guard !refitScheduled else { return }
        refitScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.disposed else { return }
            self.refitScheduled = false
            self.refitAndReanchor()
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
            let shouldRefocus = placement.side != connectorSide
                && model.surfaceState == .composing
                && panel.isVisible
                && panel.isKeyWindow
            if placement.side != connectorSide {
                invalidatePendingFocus()
                if shouldRefocus {
                    panel.makeFirstResponder(nil)
                }
                connectorSide = placement.side
                editor = nil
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
            if shouldRefocus {
                requestEditorFocus()
            }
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
            renderSignal: renderSignal,
            side: connectorSide,
            onSubmit: { [weak self] in
                self?.submitFromSurface()
            },
            onStop: { [weak self] in
                self?.stopFromSurface()
            },
            onCollapse: { [weak self] in
                self?.collapseComposition()
            },
            onRefit: { [weak self] in
                self?.scheduleRefit()
            },
            onComposerLayoutReady: { [weak self] in
                self?.handleComposerLayoutReady()
            },
            onEditorReady: { [weak self] editor in
                self?.handleEditorReady(editor)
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
