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

    func testConnectorSideFlipWhileComposingRefocusesReplacementEditor() {
        let deferred = PanelDeferredActionQueue()
        var rejectNextFocus = false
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
        let visible = NSRect(x: 0, y: 0, width: 1_000, height: 900)
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: visible
        )
        context.controller.activateFromCharacter()
        let originalEditor = context.controller.panel.firstResponder as? NSTextView
        XCTAssertNotNil(originalEditor)

        rejectNextFocus = true
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 700, width: 220, height: 180),
            visibleFrame: visible
        )
        XCTAssertEqual(context.controller.connectorSide, .below)
        XCTAssertEqual(deferred.count, 1)
        XCTAssertFalse(context.controller.panel.firstResponder === originalEditor)
        XCTAssertFalse(context.controller.panel.firstResponder is NSTextView)
        deferred.runAll()

        let replacementEditor = context.controller.panel.firstResponder as? NSTextView
        XCTAssertNotNil(replacementEditor)
        XCTAssertFalse(replacementEditor === originalEditor)
    }

    func testConnectorSideFlipDeferredFocusCannotWinAfterCollapse() {
        let deferred = PanelDeferredActionQueue()
        var rejectNextFocus = false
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
        let visible = NSRect(x: 0, y: 0, width: 1_000, height: 900)
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: visible
        )
        context.controller.activateFromCharacter()

        rejectNextFocus = true
        context.controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 700, width: 220, height: 180),
            visibleFrame: visible
        )
        XCTAssertEqual(deferred.count, 1)
        context.controller.collapseComposition()
        deferred.runAll()

        XCTAssertFalse(context.controller.panel.isKeyWindow)
        XCTAssertFalse(context.controller.panel.firstResponder is NSTextView)
        XCTAssertNotEqual(context.model.surfaceState, .composing)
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
            scheduler: PanelConversationScheduler()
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
private final class PanelNoopAnnouncer: ConversationAccessibilityAnnouncing {
    func announce(_ message: String) {}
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
    requests: [PetPresentationRequest] = []
) -> PetPresentationState {
    PetPresentationState(
        health: health,
        taskID: "task",
        turnID: turnID,
        petOwnsTurn: petOwnsTurn,
        turnStatus: nil,
        responseRevision: 0,
        activeToolCount: 0,
        pendingAttentionRequests: requests
    )
}
