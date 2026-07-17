import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class ConversationPanelTests: XCTestCase {
    func testPanelIsKeyCapableNonMainTransparentAndSuitableAcrossSpaces() {
        let panel = ConversationPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertEqual(panel.level, .floating)
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
        XCTAssertFalse(panel.isReleasedWhenClosed)
    }

    func testPassiveIsMouseTransparentHiddenOrdersOutAndComposingAcceptsInput() {
        let context = makeController()
        defer { context.controller.dispose() }
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 900)
        )

        context.model.update(
            presentation: panelPresentation(health: .connecting),
            isSubmittingInput: false
        )
        XCTAssertEqual(context.controller.renderSignal.revision, 0)
        XCTAssertTrue(context.controller.panel.isVisible)
        XCTAssertTrue(context.controller.panel.ignoresMouseEvents)
        XCTAssertFalse(context.controller.panel.isKeyWindow)

        context.model.update(
            presentation: panelPresentation(health: .ready),
            isSubmittingInput: false
        )
        context.controller.activateFromCharacter()
        XCTAssertEqual(context.model.surfaceState, .composing)
        XCTAssertFalse(context.controller.panel.ignoresMouseEvents)
        XCTAssertTrue(context.controller.panel.isVisible)

        context.model.update(
            presentation: panelPresentation(health: .unknown),
            isSubmittingInput: false
        )
        context.model.collapse()
        XCTAssertFalse(context.controller.panel.isVisible)
    }

    func testCharacterActivationActivatesAppMakesKeyAndFocusesEditorImmediately() {
        var activationCount = 0
        let context = makeController(activationHandler: { activationCount += 1 })
        defer { context.controller.dispose() }
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 900)
        )

        context.controller.activateFromCharacter()

        XCTAssertEqual(activationCount, 1)
        XCTAssertEqual(context.model.surfaceState, .composing)
        XCTAssertTrue(context.controller.panel.isKeyWindow)
        XCTAssertTrue(
            context.controller.panel.firstResponder is NSTextView,
            "first responder: \(String(describing: context.controller.panel.firstResponder))"
        )
    }

    func testEmptyDraftActivationRefitsVisibleFocusedComposerAfterSwiftUIUpdate() async {
        let context = makeController()
        defer { context.controller.dispose() }
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 900)
        )
        await settleMainActor()

        context.controller.activateFromCharacter()
        XCTAssertEqual(context.controller.renderSignal.revision, 1)
        await settleMainActor()

        assertVisibleComposer(in: context.controller, draft: "")
    }

    func testPreservedDraftReopenRefitsVisibleFocusedComposerWithoutDraftMutation() async {
        let context = makeController()
        defer { context.controller.dispose() }
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 900)
        )
        await settleMainActor()
        context.controller.activateFromCharacter()
        XCTAssertEqual(context.controller.renderSignal.revision, 1)
        context.session.composerText = "Preserve me"
        await settleMainActor()
        context.controller.collapseComposition()
        await settleMainActor()
        let preservedDraft = context.session.composerText
        XCTAssertEqual(context.controller.renderSignal.revision, 1)

        context.controller.activateFromCharacter()
        XCTAssertEqual(context.controller.renderSignal.revision, 2)
        await settleMainActor()

        XCTAssertEqual(context.session.composerText, preservedDraft)
        assertVisibleComposer(in: context.controller, draft: preservedDraft)
    }

    func testDeferredFocusCannotRestoreEditorAfterCollapse() {
        let deferred = PanelDeferredActionQueue()
        var rejectNextFocus = true
        let context = makeController(
            focusAttempt: { panel, editor in
                if rejectNextFocus {
                    rejectNextFocus = false
                    return false
                }
                return panel.makeFirstResponder(editor)
            },
            deferredFocusScheduler: deferred.schedule
        )
        defer { context.controller.dispose() }
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 900)
        )

        context.controller.activateFromCharacter()
        XCTAssertEqual(deferred.count, 1)
        context.controller.collapseComposition()
        deferred.runAll()

        XCTAssertFalse(context.controller.panel.isKeyWindow)
        XCTAssertFalse(context.controller.panel.firstResponder is NSTextView)
        XCTAssertNotEqual(context.model.surfaceState, .composing)
    }

    func testDeferredFocusCannotRestoreEditorAfterAttentionCollapse() {
        let deferred = PanelDeferredActionQueue()
        var rejectNextFocus = true
        let context = makeController(
            focusAttempt: { panel, editor in
                if rejectNextFocus {
                    rejectNextFocus = false
                    return false
                }
                return panel.makeFirstResponder(editor)
            },
            deferredFocusScheduler: deferred.schedule
        )
        defer { context.controller.dispose() }
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 900)
        )
        context.controller.activateFromCharacter()
        XCTAssertEqual(deferred.count, 1)

        context.model.update(
            presentation: panelPresentation(
                health: .needsApproval,
                requests: [
                    PetPresentationRequest(id: .integer(1), kind: .commandApproval),
                ]
            ),
            isSubmittingInput: false
        )
        deferred.runAll()

        XCTAssertEqual(context.model.surfaceState, .passive)
        XCTAssertFalse(context.controller.panel.isKeyWindow)
        XCTAssertFalse(context.controller.panel.firstResponder is NSTextView)
    }

    func testActivationThenAttentionCollapsesConversationPreservesDraftAndPresentsSettingsNonactivating() {
        let context = makeController()
        defer { context.controller.dispose() }
        let settingsWindow = PanelSettingsWindowSpy()
        settingsWindow.firstResponderOwner = "external-editor"
        let settingsController = PetPanelController(
            session: context.session,
            panel: settingsWindow,
            initialOrigin: .zero,
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 800),
            activateApplication: { XCTFail("pending attention must not activate the app") }
        )
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 900)
        )

        context.controller.activateFromCharacter()
        context.session.composerText = "Keep this draft"
        XCTAssertEqual(context.model.surfaceState, .composing)

        context.model.update(
            presentation: panelPresentation(
                health: .needsApproval,
                requests: [
                    PetPresentationRequest(id: .integer(1), kind: .commandApproval),
                ]
            ),
            isSubmittingInput: false
        )
        settingsController.presentForPendingRequest()

        XCTAssertEqual(context.model.surfaceState, .passive)
        XCTAssertEqual(context.session.composerText, "Keep this draft")
        XCTAssertFalse(context.controller.panel.isKeyWindow)
        XCTAssertFalse(context.controller.panel.firstResponder is NSTextView)
        XCTAssertEqual(settingsWindow.orderFrontRegardlessCount, 1)
        XCTAssertEqual(settingsWindow.makeKeyAndOrderFrontCount, 0)
        XCTAssertFalse(settingsWindow.isKeyWindow)
        XCTAssertEqual(settingsWindow.firstResponderOwner, "external-editor")
    }

    func testConnectorSideFlipWhileComposingPreservesEditorIdentityAndFocus() {
        let deferred = PanelDeferredActionQueue()
        let context = makeController(
            deferredFocusScheduler: deferred.schedule
        )
        defer { context.controller.dispose() }
        let visible = NSRect(x: 0, y: 0, width: 1_000, height: 900)
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: visible
        )
        context.controller.activateFromCharacter()
        let originalEditor = context.controller.panel.firstResponder as? NSTextView
        XCTAssertNotNil(originalEditor)
        XCTAssertEqual(deferred.count, 0)

        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 700, width: 220, height: 180),
            visibleFrame: visible
        )
        XCTAssertEqual(context.controller.connectorSide, .below)
        XCTAssertTrue(context.controller.panel.firstResponder === originalEditor)
        XCTAssertEqual(deferred.count, 0)
    }

    func testConnectorSideFlipDoesNotAttemptOrQueueReplacementFocus() {
        let deferred = PanelDeferredActionQueue()
        var focusAttemptCount = 0
        let context = makeController(
            focusAttempt: { panel, editor in
                focusAttemptCount += 1
                if focusAttemptCount > 1 { return false }
                return panel.makeFirstResponder(editor)
            },
            deferredFocusScheduler: deferred.schedule
        )
        defer { context.controller.dispose() }
        let visible = NSRect(x: 0, y: 0, width: 1_000, height: 900)
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: visible
        )
        context.controller.activateFromCharacter()
        let originalEditor = context.controller.panel.firstResponder
        XCTAssertEqual(focusAttemptCount, 1)

        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 700, width: 220, height: 180),
            visibleFrame: visible
        )

        XCTAssertEqual(context.controller.connectorSide, .below)
        XCTAssertEqual(focusAttemptCount, 1)
        XCTAssertEqual(deferred.count, 0)
        XCTAssertTrue(context.controller.panel.firstResponder === originalEditor)
        XCTAssertEqual(context.model.surfaceState, .composing)
    }

    func testFadingMessageRetainsIdentityAndFadeStateAcrossConnectorSideFlip() throws {
        let scheduler = PanelManualConversationScheduler(now: Date(timeIntervalSince1970: 0))
        let context = makeController(scheduler: scheduler)
        defer { context.controller.dispose() }
        let visible = NSRect(x: 0, y: 0, width: 1_000, height: 900)
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: visible
        )
        context.model.update(
            presentation: panelPresentation(
                health: .working,
                turnID: "turn",
                responseRevision: 1
            ),
            isSubmittingInput: false,
            responseText: "Stable fading reply"
        )
        context.model.update(
            presentation: panelPresentation(
                health: .unknown,
                turnStatus: .completed,
                responseRevision: 1
            ),
            isSubmittingInput: false
        )
        scheduler.advance(to: Date(timeIntervalSince1970: 8))
        let before = try XCTUnwrap(context.model.displayMessages.first)
        XCTAssertEqual(before.fadeState, .fading(targetOpacity: 0, duration: 22))

        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 700, width: 220, height: 180),
            visibleFrame: visible
        )

        let after = try XCTUnwrap(context.model.displayMessages.first)
        XCTAssertEqual(context.controller.connectorSide, .below)
        XCTAssertEqual(after.id, before.id)
        XCTAssertEqual(after.fadeState, before.fadeState)
    }

    func testEscapeAndResignKeyCollapseAfterOrderingOutAndPreserveDraft() {
        let context = makeController()
        defer { context.controller.dispose() }
        context.session.composerText = "Preserve me"
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 900)
        )
        context.controller.activateFromCharacter()

        context.controller.collapseComposition()

        XCTAssertEqual(context.session.composerText, "Preserve me")
        XCTAssertEqual(context.model.surfaceState, .hidden)
        XCTAssertFalse(context.controller.panel.isVisible)

        context.model.update(
            presentation: panelPresentation(health: .ready),
            isSubmittingInput: false
        )
        context.controller.activateFromCharacter()
        context.controller.windowDidResignKey(
            Notification(name: NSWindow.didResignKeyNotification, object: context.controller.panel)
        )

        XCTAssertEqual(context.session.composerText, "Preserve me")
        XCTAssertEqual(context.model.surfaceState, .passive)
        XCTAssertTrue(context.controller.panel.isVisible)
        XCTAssertTrue(context.controller.panel.ignoresMouseEvents)
        XCTAssertFalse(context.controller.panel.isKeyWindow)
    }

    func testCollapsePerformsOneReentrancyGuardedPresentationChange() {
        let context = makeController()
        defer { context.controller.dispose() }
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 900)
        )
        context.controller.activateFromCharacter()
        let revision = context.controller.presentationTransitionRevision

        context.controller.collapseComposition()

        XCTAssertEqual(context.controller.presentationTransitionRevision, revision + 1)
        XCTAssertFalse(context.controller.panel.isKeyWindow)
    }

    func testModelAndHostedHeightChangesRefitAndReanchorAtExactWidth() async {
        let context = makeController()
        defer { context.controller.dispose() }
        let character = NSRect(x: 420, y: 300, width: 220, height: 352)
        let visible = NSRect(x: 0, y: 0, width: 1_200, height: 1_000)
        context.controller.setAnchor(characterFrame: character, visibleFrame: visible)
        context.model.update(
            presentation: panelPresentation(health: .connecting),
            isSubmittingInput: false
        )
        await settleMainActor()
        let passiveFrame = context.controller.panel.frame

        context.model.update(
            presentation: panelPresentation(health: .ready),
            isSubmittingInput: false
        )
        context.controller.activateFromCharacter()
        context.session.composerText = "One\nTwo\nThree\nFour"
        await settleMainActor()
        let composingFrame = context.controller.panel.frame
        let expected = CharacterPlacement.conversationPlacement(
            surfaceSize: composingFrame.size,
            characterFrame: character,
            visibleFrame: visible
        )

        XCTAssertEqual(passiveFrame.width, ConversationPanelController.contentWidth)
        XCTAssertEqual(composingFrame.width, ConversationPanelController.contentWidth)
        XCTAssertNotEqual(composingFrame.height, passiveFrame.height)
        XCTAssertEqual(composingFrame, expected.frame)
        XCTAssertEqual(context.controller.connectorSide, expected.side)
    }

    func testDisposalOrdersOutCancelsObservationAndDisposesModel() {
        let context = makeController()
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 900)
        )
        context.controller.activateFromCharacter()
        XCTAssertTrue(context.controller.panel.isVisible)

        context.controller.dispose()
        let renderRevision = context.controller.renderSignal.revision
        context.controller.activateFromCharacter()
        context.model.update(
            presentation: panelPresentation(health: .connecting),
            isSubmittingInput: false
        )

        XCTAssertEqual(context.controller.renderSignal.revision, renderRevision)
        XCTAssertFalse(context.controller.panel.isVisible)
    }

    private func makeController(
        scheduler: any ConversationScheduling = PanelConversationScheduler(),
        activationHandler: @escaping @MainActor () -> Void = {},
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
    ) -> (
        controller: ConversationPanelController,
        model: ConversationSurfaceModel,
        session: PetSession
    ) {
        let session = PetSession(
            serviceFactory: { PanelUnusedCodexService() },
            preferencesStore: PanelPetPreferencesStore(),
            cwd: ""
        )
        let model = ConversationSurfaceModel(
            initialPresentation: panelPresentation(health: .ready),
            isSubmittingInput: false,
            scheduler: scheduler
        )
        let controller = ConversationPanelController(
            session: session,
            model: model,
            characterSettings: CharacterSettingsModel(),
            announcer: PanelNoopAnnouncer(),
            activationHandler: activationHandler,
            focusAttempt: focusAttempt,
            deferredFocusScheduler: deferredFocusScheduler
        )
        return (controller, model, session)
    }

    private func assertVisibleComposer(
        in controller: ConversationPanelController,
        draft: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let panel = controller.panel
        XCTAssertTrue(panel.isKeyWindow, file: file, line: line)
        XCTAssertGreaterThan(
            panel.frame.height,
            40,
            "composer panel remained at its hidden one-point fitting height",
            file: file,
            line: line
        )
        let editor = panel.firstResponder as? NSTextView
        XCTAssertNotNil(editor, file: file, line: line)
        XCTAssertEqual(editor?.string, draft, file: file, line: line)
        XCTAssertFalse(editor?.isHiddenOrHasHiddenAncestor ?? true, file: file, line: line)
        XCTAssertGreaterThan(editor?.visibleRect.height ?? 0, 0, file: file, line: line)
    }

    private func settleMainActor() async {
        for _ in 0..<3 {
            await withCheckedContinuation { continuation in
                RunLoop.main.perform(inModes: [.common]) {
                    continuation.resume()
                }
            }
        }
    }
}

final class ConversationPanelSourceContractTests: XCTestCase {
    func testSideChangesUseStableHostedRootAndLayoutChildren() throws {
        let panelSource = try conversationSource(named: "ConversationPanel.swift")
        let viewSource = try conversationSource(named: "ConversationSurfaceView.swift")

        XCTAssertFalse(panelSource.contains("hostingController.rootView ="))
        XCTAssertTrue(panelSource.contains("ConversationPanelPresentation"))
        XCTAssertTrue(viewSource.contains("@ObservedObject var presentation"))
        XCTAssertTrue(viewSource.contains("struct ConversationConnectedSurfaceLayout: Layout"))
        XCTAssertFalse(viewSource.contains("if side == .below"))
    }

    private func conversationSource(named name: String) throws -> String {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try String(
            contentsOf: repository.appendingPathComponent("DesktopPet/Conversation/\(name)"),
            encoding: .utf8
        )
    }
}

@MainActor
private final class PanelDeferredActionQueue {
    private var actions: [@MainActor () -> Void] = []

    var count: Int { actions.count }

    func schedule(_ action: @escaping @MainActor () -> Void) {
        actions.append(action)
    }

    func runAll() {
        let pending = actions
        actions.removeAll()
        pending.forEach { $0() }
    }
}

@MainActor
private final class PanelConversationScheduler: ConversationScheduling {
    final class Cancellation: ConversationScheduledCancellation {
        func cancel() {}
    }

    var now = Date(timeIntervalSince1970: 0)

    func schedule(
        at deadline: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduledCancellation {
        Cancellation()
    }
}

@MainActor
private final class PanelManualConversationScheduler: ConversationScheduling {
    final class Cancellation: ConversationScheduledCancellation {
        var isCancelled = false
        var isFinished = false

        func cancel() {
            isCancelled = true
        }
    }

    struct Entry {
        let deadline: Date
        let action: @MainActor () -> Void
        let cancellation: Cancellation
    }

    var now: Date
    private var entries: [Entry] = []

    init(now: Date) {
        self.now = now
    }

    func schedule(
        at deadline: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduledCancellation {
        let cancellation = Cancellation()
        entries.append(Entry(deadline: deadline, action: action, cancellation: cancellation))
        return cancellation
    }

    func advance(to target: Date) {
        while let index = entries.indices
            .filter({ !entries[$0].cancellation.isCancelled && !entries[$0].cancellation.isFinished })
            .filter({ entries[$0].deadline <= target })
            .min(by: { entries[$0].deadline < entries[$1].deadline }) {
            now = entries[index].deadline
            entries[index].cancellation.isFinished = true
            entries[index].action()
        }
        now = target
    }
}

@MainActor
private final class PanelNoopAnnouncer: ConversationAccessibilityAnnouncing {
    func announce(_ message: String) {}
}

@MainActor
private final class PanelSettingsWindowSpy: PetPanelWindowing {
    var frame = NSRect.zero
    var isVisible = false
    private(set) var orderFrontRegardlessCount = 0
    private(set) var makeKeyAndOrderFrontCount = 0
    private(set) var isKeyWindow = false
    var firstResponderOwner: String?

    func setFrame(_ frame: NSRect, display _: Bool) {
        self.frame = frame
    }

    func orderOut(_: Any?) {
        isVisible = false
    }

    func orderFrontRegardless() {
        orderFrontRegardlessCount += 1
        isVisible = true
    }

    func makeKeyAndOrderFront(_: Any?) {
        makeKeyAndOrderFrontCount += 1
        isVisible = true
        isKeyWindow = true
        firstResponderOwner = "settings-panel"
    }
}

private final class PanelUnusedCodexService: CodexServing {
    func connect(eventHandler: @escaping @Sendable (CodexEvent) async -> Void) async throws -> ConnectionInfo { fatalError() }
    func listRecentThreads(cwd: String, limit: Int) async throws -> [ThreadSummary] { fatalError() }
    func listModels() async throws -> [ModelOption] { fatalError() }
    func startThread(cwd: String) async throws -> ThreadInfo { fatalError() }
    func resumeThread(threadId: String, cwd: String) async throws -> ThreadInfo { fatalError() }
    func unsubscribeThread(threadId: String) async throws { fatalError() }
    func startTurn(threadId: String, text: String, overrides: TurnOverrides) async throws -> TurnInfo { fatalError() }
    func steerTurn(threadId: String, expectedTurnId: String, text: String) async throws { fatalError() }
    func interrupt(threadId: String, turnId: String) async throws { fatalError() }
    func respond(requestId: RPCID, result: JSONValue) async throws { fatalError() }
    func disconnect() async {}
}

private final class PanelPetPreferencesStore: PetPreferencesStoring, @unchecked Sendable {
    func load() -> PetPreferences { PetPreferences() }
    func save(_ preferences: PetPreferences) {}
}

private func panelPresentation(
    health: PetPresentationHealth,
    turnID: String? = nil,
    petOwnsTurn: Bool = true,
    turnStatus: PetPresentationTurnStatus? = nil,
    responseRevision: UInt64 = 0,
    requests: [PetPresentationRequest] = []
) -> PetPresentationState {
    PetPresentationState(
        health: health,
        taskID: "task",
        turnID: turnID,
        petOwnsTurn: petOwnsTurn,
        turnStatus: turnStatus,
        responseRevision: responseRevision,
        activeToolCount: 0,
        pendingAttentionRequests: requests
    )
}
