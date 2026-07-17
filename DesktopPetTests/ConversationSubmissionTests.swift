import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class ConversationSubmissionTests: XCTestCase {
    func testSuccessfulSendAndSteerCollapseWhileStopPreservesDraft() async throws {
        let service = ConversationCodexService()
        let context = await makeConnectedController(service: service)
        defer { context.controller.dispose() }

        context.session.composerText = "Send this"
        context.controller.activateFromCharacter()
        await context.controller.submitComposition()

        let sentTexts = await service.sentTexts
        XCTAssertEqual(sentTexts, ["Send this"])
        XCTAssertEqual(context.session.composerText, "")
        XCTAssertEqual(context.model.surfaceState, .passive)
        XCTAssertEqual(context.model.displayMessages.last?.text, "Thinking…")

        context.session.composerText = "Steer this"
        context.controller.activateFromCharacter()
        await context.controller.submitComposition()

        let steeredTexts = await service.steeredTexts
        XCTAssertEqual(steeredTexts, ["Steer this"])
        XCTAssertEqual(context.session.composerText, "")
        XCTAssertEqual(context.model.surfaceState, .passive)

        context.session.composerText = "Keep while stopping"
        await context.controller.stopComposition()

        let interruptCount = await service.interruptCount
        XCTAssertEqual(interruptCount, 1)
        XCTAssertEqual(context.session.composerText, "Keep while stopping")
    }

    func testSuccessfulSendWithIndependentlyRestoredSameDraftStaysCollapsed() async {
        let gate = ConversationSubmissionGate()
        let service = ConversationCodexService(startGate: gate)
        let context = await makeConnectedController(service: service)
        defer { context.controller.dispose() }
        context.session.composerText = "Same text"
        context.controller.activateFromCharacter()

        let submission = Task { @MainActor in
            await context.controller.submitComposition()
        }
        await gate.waitUntilEntered()
        context.session.composerText = "Same text"
        await gate.open()
        await submission.value

        XCTAssertEqual(context.session.composerText, "Same text")
        XCTAssertEqual(context.model.surfaceState, .passive)
        XCTAssertFalse(context.controller.panel.isKeyWindow)
    }

    func testOldTaskCompletionCannotReopenDraftOnReplacementTask() async {
        let gate = ConversationSubmissionGate()
        let service = ConversationCodexService(failStart: true, startGate: gate)
        let context = await makeConnectedController(service: service)
        defer { context.controller.dispose() }
        context.session.composerText = "Old task draft"
        context.controller.activateFromCharacter()

        let submission = Task { @MainActor in
            await context.controller.submitComposition()
        }
        await gate.waitUntilEntered()
        context.session.receive(.disconnected("Task changed"))
        await service.setTaskID("replacement-task")
        await context.session.reconnect()
        context.session.composerText = "Old task draft"
        await gate.open()
        await submission.value

        XCTAssertEqual(context.session.presentationState.taskID, "replacement-task")
        XCTAssertEqual(context.session.composerText, "Old task draft")
        XCTAssertNotEqual(context.model.surfaceState, .composing)
        XCTAssertFalse(context.controller.panel.isKeyWindow)
    }

    func testNewerCollapseActionPreventsFailedSubmissionRefocus() async {
        let gate = ConversationSubmissionGate()
        let service = ConversationCodexService(failStart: true, startGate: gate)
        let context = await makeConnectedController(service: service)
        defer { context.controller.dispose() }
        context.session.composerText = "Dismiss this failure"
        context.controller.activateFromCharacter()

        let submission = Task { @MainActor in
            await context.controller.submitComposition()
        }
        await gate.waitUntilEntered()
        context.controller.collapseComposition()
        await gate.open()
        await submission.value

        XCTAssertFalse(context.session.composerText.isEmpty)
        XCTAssertNotEqual(context.model.surfaceState, .composing)
        XCTAssertFalse(context.controller.panel.isKeyWindow)
    }

    func testDisposalDuringFailedSubmissionCannotReopenOrRefocus() async {
        let gate = ConversationSubmissionGate()
        let service = ConversationCodexService(failStart: true, startGate: gate)
        let context = await makeConnectedController(service: service)
        context.session.composerText = "Dispose this failure"
        context.controller.activateFromCharacter()

        let submission = Task { @MainActor in
            await context.controller.submitComposition()
        }
        await gate.waitUntilEntered()
        context.controller.dispose()
        await gate.open()
        await submission.value

        XCTAssertEqual(context.session.composerText, "Dispose this failure")
        XCTAssertFalse(context.controller.panel.isVisible)
        XCTAssertFalse(context.controller.panel.firstResponder is NSTextView)
    }

    func testDisposeCancelsSurfaceSubmissionTaskAndReleasesController() async {
        let gate = ConversationSubmissionGate()
        let service = ConversationCodexService(failStart: true, startGate: gate)
        let store = SubmissionPetPreferencesStore(
            PetPreferences(selectedFolderPath: NSTemporaryDirectory())
        )
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: store
        )
        await session.connect()
        let surface = makeSurfaceSubmissionController(session: session)
        startSurfaceSubmission(surface.controller, session: session)
        await gate.waitUntilEntered()

        autoreleasepool {
            disposeSurfaceSubmissionController(surface.controller)
        }

        XCTAssertNil(surface.reference.value)
        await gate.open()
        await service.waitUntilStartFinished()
        let cancellationObserved = await service.startCancellationObserved
        XCTAssertTrue(cancellationObserved)
        XCTAssertNotEqual(surface.model.surfaceState, .composing)
    }

    func testDisposedControllerReleasesWithoutSurfaceTask() {
        weak var releasedController: ConversationPanelController?
        autoreleasepool {
            let session = PetSession(
                serviceFactory: { ConversationCodexService() },
                preferencesStore: SubmissionPetPreferencesStore(PetPreferences())
            )
            let model = ConversationSurfaceModel(session: session)
            let controller = ConversationPanelController(
                session: session,
                model: model,
                characterSettings: CharacterSettingsModel(),
                announcer: SubmissionNoopAnnouncer(),
                activationHandler: {}
            )
            releasedController = controller
            controller.dispose()
        }

        XCTAssertNil(releasedController)
    }

    private func makeSurfaceSubmissionController(
        session: PetSession
    ) -> (
        controller: ConversationPanelControllerOwner,
        reference: WeakConversationPanelControllerReference,
        model: ConversationSurfaceModel
    ) {
        autoreleasepool {
            let model = ConversationSurfaceModel(session: session)
            let controller = ConversationPanelController(
                session: session,
                model: model,
                characterSettings: CharacterSettingsModel(),
                announcer: SubmissionNoopAnnouncer(),
                activationHandler: {}
            )
            let reference = WeakConversationPanelControllerReference(controller)
            return (ConversationPanelControllerOwner(controller), reference, model)
        }
    }

    private func startSurfaceSubmission(
        _ owner: ConversationPanelControllerOwner,
        session: PetSession
    ) {
        guard let controller = owner.value else {
            XCTFail("Expected a conversation panel controller")
            return
        }
        session.composerText = "Cancel this surface task"
        controller.activateFromCharacter()
        controller.submitFromSurface()
    }

    private func disposeSurfaceSubmissionController(
        _ owner: ConversationPanelControllerOwner
    ) {
        guard let controller = owner.value else {
            XCTFail("Expected a conversation panel controller")
            return
        }
        let countBeforeDisposal = controller.activeActionTaskCount
        controller.dispose()
        let countAfterDisposal = controller.activeActionTaskCount
        owner.value = nil
        XCTAssertEqual(countBeforeDisposal, 1)
        XCTAssertEqual(countAfterDisposal, 0)
    }

    func testFailedSendRestoresDraftReopensAndRefocuses() async {
        let service = ConversationCodexService(failStart: true)
        let context = await makeConnectedController(service: service)
        defer { context.controller.dispose() }
        context.session.composerText = "Retry send"
        context.controller.activateFromCharacter()

        await context.controller.submitComposition()

        XCTAssertEqual(context.session.composerText, "Retry send")
        XCTAssertEqual(
            context.model.surfaceState,
            .composing,
            "eligible=\(String(describing: context.model.eligibleAction)) "
                + "attention=\(context.model.attentionRevision) "
                + "submitting=\(context.session.isSubmittingInput) "
                + "connection=\(context.session.connectionState) "
                + "turnActive=\(context.session.isTurnActive) "
                + "health=\(context.session.healthState) "
                + "presentation=\(context.session.presentationState)"
        )
        XCTAssertTrue(context.controller.panel.isKeyWindow)
        XCTAssertTrue(
            context.controller.panel.firstResponder is NSTextView,
            "first responder: \(String(describing: context.controller.panel.firstResponder))"
        )
    }

    func testFailedSendWithDraftAddedWhilePendingReopensMergedRestoration() async {
        let gate = ConversationSubmissionGate()
        let service = ConversationCodexService(failStart: true, startGate: gate)
        let context = await makeConnectedController(service: service)
        defer { context.controller.dispose() }
        context.session.composerText = "Retry send"
        context.controller.activateFromCharacter()

        let submission = Task { @MainActor in
            await context.controller.submitComposition()
        }
        await gate.waitUntilEntered()
        context.session.composerText = "New draft"
        await gate.open()
        await submission.value

        XCTAssertEqual(context.session.composerText, "Retry send\nNew draft")
        XCTAssertEqual(context.model.surfaceState, .composing)
        XCTAssertTrue(context.controller.panel.isKeyWindow)
        XCTAssertTrue(context.controller.panel.firstResponder is NSTextView)
    }

    func testFailedSteerRestoresDraftReopensAndRefocuses() async {
        let service = ConversationCodexService(failSteer: true)
        let context = await makeConnectedController(service: service)
        defer { context.controller.dispose() }
        context.session.composerText = "Start"
        context.controller.activateFromCharacter()
        await context.controller.submitComposition()
        context.session.composerText = "Retry steer"
        context.controller.activateFromCharacter()

        await context.controller.submitComposition()

        XCTAssertEqual(context.session.composerText, "Retry steer")
        XCTAssertEqual(context.model.surfaceState, .composing)
        XCTAssertTrue(
            context.controller.panel.firstResponder is NSTextView,
            "first responder: \(String(describing: context.controller.panel.firstResponder))"
        )
    }

    func testSubmissionImmediatelyShowsThinkingAndNewAttentionPreventsFailureRefocus() async {
        let gate = ConversationSubmissionGate()
        let service = ConversationCodexService(failStart: true, startGate: gate)
        let context = await makeConnectedController(service: service)
        defer { context.controller.dispose() }
        context.session.composerText = "Blocked send"
        context.controller.activateFromCharacter()

        let submission = Task { @MainActor in
            await context.controller.submitComposition()
        }
        await gate.waitUntilEntered()
        XCTAssertEqual(context.model.surfaceState, .passive)
        XCTAssertEqual(context.model.displayMessages.last?.text, "Thinking…")

        await service.emitAttention()
        await gate.open()
        await submission.value

        XCTAssertEqual(context.session.composerText, "Blocked send")
        XCTAssertEqual(context.model.surfaceState, .passive)
        XCTAssertEqual(
            context.model.displayMessages.last?.text,
            "Approval needed — open Activity."
        )
        XCTAssertFalse(context.controller.panel.isKeyWindow)
    }

    private func makeConnectedController(
        service: ConversationCodexService
    ) async -> (
        controller: ConversationPanelController,
        model: ConversationSurfaceModel,
        session: PetSession
    ) {
        let store = SubmissionPetPreferencesStore(
            PetPreferences(selectedFolderPath: NSTemporaryDirectory())
        )
        let session = PetSession(
            serviceFactory: { service },
            preferencesStore: store
        )
        await session.connect()
        let model = ConversationSurfaceModel(session: session)
        let controller = ConversationPanelController(
            session: session,
            model: model,
            characterSettings: CharacterSettingsModel(),
            announcer: SubmissionNoopAnnouncer(),
            activationHandler: {}
        )
        controller.setAnchor(
            characterFrame: NSRect(x: 300, y: 200, width: 220, height: 352),
            visibleFrame: NSRect(x: 0, y: 0, width: 1_000, height: 900)
        )
        return (controller, model, session)
    }
}

private enum ConversationSubmissionError: Error {
    case start
    case steer
}

private actor ConversationSubmissionGate {
    private var entered = false
    private var isOpen = false
    private var entryContinuations: [CheckedContinuation<Void, Never>] = []
    private var openContinuations: [CheckedContinuation<Void, Never>] = []

    func waitUntilEntered() async {
        guard !entered else { return }
        await withCheckedContinuation { entryContinuations.append($0) }
    }

    func wait() async {
        entered = true
        let entries = entryContinuations
        entryContinuations.removeAll()
        entries.forEach { $0.resume() }
        guard !isOpen else { return }
        await withCheckedContinuation { openContinuations.append($0) }
    }

    func open() {
        isOpen = true
        let continuations = openContinuations
        openContinuations.removeAll()
        continuations.forEach { $0.resume() }
    }
}

private actor ConversationCodexService: CodexServing {
    private let failStart: Bool
    private let failSteer: Bool
    private let startGate: ConversationSubmissionGate?
    private var taskID = "task"
    private var startFinished = false
    private var startFinishContinuations: [CheckedContinuation<Void, Never>] = []
    private(set) var startCancellationObserved = false
    private var eventHandler: (@Sendable (CodexEvent) async -> Void)?
    private(set) var sentTexts: [String] = []
    private(set) var steeredTexts: [String] = []
    private(set) var interruptCount = 0

    init(
        failStart: Bool = false,
        failSteer: Bool = false,
        startGate: ConversationSubmissionGate? = nil
    ) {
        self.failStart = failStart
        self.failSteer = failSteer
        self.startGate = startGate
    }

    func connect(
        eventHandler: @escaping @Sendable (CodexEvent) async -> Void
    ) async throws -> ConnectionInfo {
        self.eventHandler = eventHandler
        return ConnectionInfo(
            codexVersion: "test",
            codexHome: "/tmp",
            userAgent: "tests",
            warning: nil
        )
    }

    func listRecentThreads(cwd: String, limit: Int) async throws -> [ThreadSummary] { [] }
    func listModels() async throws -> [ModelOption] { [] }

    func startThread(cwd: String) async throws -> ThreadInfo {
        ThreadInfo(
            id: taskID,
            name: "Task",
            preview: "Preview",
            cwd: cwd,
            recencyDate: Date(timeIntervalSince1970: 0),
            runtimeStatus: .idle,
            model: "test",
            sandbox: "workspace-write",
            approvalPolicy: "on-request",
            approvalsReviewer: "user"
        )
    }

    func resumeThread(threadId: String, cwd: String) async throws -> ThreadInfo {
        try await startThread(cwd: cwd)
    }

    func unsubscribeThread(threadId: String) async throws {}

    func startTurn(
        threadId: String,
        text: String,
        overrides: TurnOverrides
    ) async throws -> TurnInfo {
        defer {
            startFinished = true
            let continuations = startFinishContinuations
            startFinishContinuations.removeAll()
            continuations.forEach { $0.resume() }
        }
        sentTexts.append(text)
        if let startGate { await startGate.wait() }
        if Task.isCancelled {
            startCancellationObserved = true
            throw CancellationError()
        }
        if failStart { throw ConversationSubmissionError.start }
        return TurnInfo(id: "turn")
    }

    func steerTurn(threadId: String, expectedTurnId: String, text: String) async throws {
        steeredTexts.append(text)
        if failSteer { throw ConversationSubmissionError.steer }
    }

    func interrupt(threadId: String, turnId: String) async throws {
        interruptCount += 1
    }

    func respond(requestId: RPCID, result: JSONValue) async throws {}
    func disconnect() async { eventHandler = nil }

    func emitAttention() async {
        await eventHandler?(
            .pendingRequest(
                PendingServerRequest(
                    id: .integer(99),
                    method: "item/commandExecution/requestApproval",
                    params: .object([
                        "threadId": .string("task"),
                        "turnId": .string("turn"),
                        "command": .string("pwd"),
                    ])
                )
            )
        )
    }

    func setTaskID(_ taskID: String) {
        self.taskID = taskID
    }

    func waitUntilStartFinished() async {
        guard !startFinished else { return }
        await withCheckedContinuation { startFinishContinuations.append($0) }
    }
}

@MainActor
private final class WeakConversationPanelControllerReference {
    weak var value: ConversationPanelController?

    init(_ value: ConversationPanelController) {
        self.value = value
    }
}

@MainActor
private final class ConversationPanelControllerOwner {
    var value: ConversationPanelController?

    init(_ value: ConversationPanelController) {
        self.value = value
    }
}

private final class SubmissionPetPreferencesStore: PetPreferencesStoring, @unchecked Sendable {
    private var preferences: PetPreferences

    init(_ preferences: PetPreferences) {
        self.preferences = preferences
    }

    func load() -> PetPreferences { preferences }
    func save(_ preferences: PetPreferences) { self.preferences = preferences }
}

@MainActor
private final class SubmissionNoopAnnouncer: ConversationAccessibilityAnnouncing {
    func announce(_ message: String) {}
}
