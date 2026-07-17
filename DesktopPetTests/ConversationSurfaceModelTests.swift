import Combine
import XCTest
@testable import DesktopPet

@MainActor
final class ConversationSurfaceModelTests: XCTestCase {
    func testHydrationIsSilentForExistingResponseAndAttention() {
        let scheduler = ManualConversationScheduler(now: date(100))
        let model = ConversationSurfaceModel(
            initialPresentation: state(
                health: .needsApproval,
                turnStatus: .completed,
                responseRevision: 9,
                requests: [request(.commandApproval)]
            ),
            isSubmittingInput: false,
            scheduler: scheduler
        )

        XCTAssertEqual(model.surfaceState, .hidden)
        XCTAssertTrue(model.displayMessages.isEmpty)
        XCTAssertEqual(scheduler.scheduleCount, 0)
    }

    func testStreamingUsesStableIDAndLeadingTrailing250MillisecondBoundary() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)

        model.update(
            presentation: state(health: .working, turnID: "turn-1", responseRevision: 1),
            isSubmittingInput: false,
            responseText: "Hello"
        )
        let id = try! XCTUnwrap(response(in: model)?.id)
        XCTAssertEqual(response(in: model)?.text, "Hello")

        scheduler.now = date(0.1)
        model.update(
            presentation: state(health: .working, turnID: "turn-1", responseRevision: 2),
            isSubmittingInput: false,
            responseText: "Hello world"
        )
        XCTAssertEqual(response(in: model)?.text, "Hello")
        XCTAssertEqual(scheduler.activeDeadlines, [date(0.25)])

        scheduler.advance(to: date(0.249))
        XCTAssertEqual(response(in: model)?.text, "Hello")
        scheduler.advance(to: date(0.25))
        XCTAssertEqual(response(in: model)?.text, "Hello world")
        XCTAssertEqual(response(in: model)?.id, id)

        scheduler.now = date(0.3)
        model.update(
            presentation: state(health: .working, turnID: "turn-1", responseRevision: 3),
            isSubmittingInput: false,
            responseText: "Hello world again"
        )
        XCTAssertEqual(scheduler.activeDeadlines, [date(0.5)])
        scheduler.advance(to: date(0.5))
        XCTAssertEqual(response(in: model)?.text, "Hello world again")
        XCTAssertEqual(response(in: model)?.id, id)
    }

    func testCompletionFinalizesTrackedStreamAfterTurnIDClears() throws {
        let scheduler = ManualConversationScheduler(now: date(10))
        let model = makeModel(scheduler: scheduler)
        model.update(
            presentation: state(health: .working, turnID: "turn-1", responseRevision: 1),
            isSubmittingInput: false,
            responseText: "A bounded reply."
        )
        let id = try XCTUnwrap(response(in: model)?.id)

        scheduler.now = date(11)
        model.update(
            presentation: state(health: .unknown, turnStatus: .completed, responseRevision: 1),
            isSubmittingInput: false
        )

        let message = try XCTUnwrap(response(in: model))
        XCTAssertEqual(message.id, id)
        XCTAssertEqual(message.finalizedAt, date(11))
        XCTAssertEqual(scheduler.activeDeadlines, [date(19)])
    }

    func testFourthFinalizedResponseImmediatelyEvictsOldest() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)

        for index in 1...4 {
            scheduler.now = date(Double(index))
            model.update(
                presentation: state(
                    health: .working,
                    turnID: "turn-\(index)",
                    responseRevision: UInt64(index)
                ),
                isSubmittingInput: false,
                responseText: "Reply \(index)"
            )
            model.update(
                presentation: state(
                    health: .unknown,
                    turnStatus: .completed,
                    responseRevision: UInt64(index)
                ),
                isSubmittingInput: false
            )
        }

        XCTAssertEqual(model.displayMessages.map(\.text), ["Reply 2", "Reply 3", "Reply 4"])
    }

    func testOpacityUsesExactHoldFadeRemovalAndSequenceMultipliers() throws {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        finalize(text: "Oldest", turn: "one", revision: 1, model: model)
        scheduler.now = date(1)
        finalize(text: "Middle", turn: "two", revision: 2, model: model)
        scheduler.now = date(2)
        finalize(text: "Newest", turn: "three", revision: 3, model: model)

        XCTAssertEqual(model.opacity(for: model.displayMessages[2]), 1.0, accuracy: 0.000_001)
        XCTAssertEqual(model.opacity(for: model.displayMessages[1]), 0.55, accuracy: 0.000_001)
        XCTAssertEqual(model.opacity(for: model.displayMessages[0]), 0.28, accuracy: 0.000_001)

        let singleScheduler = ManualConversationScheduler(now: date(100))
        let single = makeModel(scheduler: singleScheduler)
        finalize(text: "Timed", turn: "timed", revision: 1, model: single)
        let message = try XCTUnwrap(single.displayMessages.first)
        singleScheduler.advance(to: date(108))
        XCTAssertEqual(single.opacity(for: message), 1.0, accuracy: 0.000_001)
        singleScheduler.advance(to: date(119))
        XCTAssertEqual(single.opacity(for: message), 0.5, accuracy: 0.000_001)
        singleScheduler.advance(to: date(129))
        XCTAssertEqual(single.opacity(for: message), 1.0 / 22.0, accuracy: 0.000_001)
        singleScheduler.advance(to: date(130))
        XCTAssertTrue(single.displayMessages.isEmpty)
        XCTAssertEqual(single.surfaceState, .hidden)
    }

    func testSchedulerKeepsOneWakeAndTargetsOnlyMeaningfulBoundaries() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        finalize(text: "Timed", turn: "one", revision: 1, model: model)

        XCTAssertEqual(scheduler.maximumActiveCount, 1)
        XCTAssertEqual(scheduler.activeDeadlines, [date(8)])
        scheduler.advance(to: date(8))
        XCTAssertEqual(scheduler.activeDeadlines, [date(30)])
        scheduler.advance(to: date(30))
        XCTAssertTrue(scheduler.activeDeadlines.isEmpty)
        XCTAssertEqual(scheduler.maximumActiveCount, 1)
        XCTAssertFalse(scheduler.allDeadlines.contains { deadline in
            deadline.timeIntervalSince1970.rounded() == deadline.timeIntervalSince1970
                && deadline.timeIntervalSince1970 > 0
                && deadline.timeIntervalSince1970 < 8
        })
    }

    func testFadeStartPublishesExactAnimationTargetWithoutIntermediateWakes() throws {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        finalize(text: "Fade visibly", turn: "one", revision: 1, model: model)
        var observedFadeStates: [ConversationDisplayMessage.FadeState] = []
        let observation = model.$displayMessages
            .dropFirst()
            .sink { messages in
                if let message = messages.first {
                    observedFadeStates.append(message.fadeState)
                }
            }

        XCTAssertEqual(model.displayMessages.first?.fadeState, .steady)
        XCTAssertEqual(scheduler.activeDeadlines, [date(8)])
        scheduler.advance(to: date(8))

        let fading = try XCTUnwrap(model.displayMessages.first)
        XCTAssertEqual(
            fading.fadeState,
            .fading(targetOpacity: 0, duration: 22)
        )
        XCTAssertEqual(
            observedFadeStates.last,
            .fading(targetOpacity: 0, duration: 22)
        )
        XCTAssertEqual(scheduler.activeDeadlines, [date(30)])
        XCTAssertEqual(scheduler.allDeadlines, [date(8), date(30)])
        withExtendedLifetime(observation) {}
    }

    func testConfirmedTaskReplacementClearsMessagesAndInvalidatesStaleWake() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        finalize(text: "Old task", turn: "one", revision: 1, model: model)
        let staleWake = scheduler.lastScheduledAction

        model.update(
            presentation: state(health: .ready, taskID: "task-2", responseRevision: 2),
            isSubmittingInput: false,
            responseText: "Must not replay"
        )

        XCTAssertTrue(model.displayMessages.isEmpty)
        XCTAssertEqual(model.surfaceState, .hidden)
        XCTAssertTrue(scheduler.activeDeadlines.isEmpty)
        staleWake?()
        XCTAssertTrue(model.displayMessages.isEmpty)
    }

    func testTaskReplacementTracksIdentityAcrossTransientNilPublication() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        finalize(text: "Old task", turn: "one", revision: 1, model: model)
        let staleWake = scheduler.lastScheduledAction

        model.update(
            presentation: state(
                health: .unknown,
                taskID: nil,
                responseRevision: 1
            ),
            isSubmittingInput: false
        )
        XCTAssertEqual(model.displayMessages.map(\.text), ["Old task"])

        model.update(
            presentation: state(
                health: .unknown,
                taskID: "task-2",
                responseRevision: 1
            ),
            isSubmittingInput: false
        )

        XCTAssertTrue(model.displayMessages.isEmpty)
        XCTAssertTrue(scheduler.activeDeadlines.isEmpty)
        staleWake?()
        XCTAssertTrue(model.displayMessages.isEmpty)
    }

    func testSameTaskReturningAfterTransientNilDoesNotClearProjection() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        finalize(text: "Same task", turn: "one", revision: 1, model: model)

        model.update(
            presentation: state(
                health: .unknown,
                taskID: nil,
                responseRevision: 1
            ),
            isSubmittingInput: false
        )
        model.update(
            presentation: state(
                health: .unknown,
                taskID: "task-1",
                responseRevision: 1
            ),
            isSubmittingInput: false
        )

        XCTAssertEqual(model.displayMessages.map(\.text), ["Same task"])
        XCTAssertEqual(scheduler.activeDeadlines, [date(8)])
    }

    func testDisposeCancelsWakeAndStaleCallbackIsSafe() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        finalize(text: "Keep stable", turn: "one", revision: 1, model: model)
        let staleWake = scheduler.lastScheduledAction

        model.dispose()

        XCTAssertTrue(scheduler.activeDeadlines.isEmpty)
        XCTAssertEqual(scheduler.cancelCount, 1)
        scheduler.now = date(40)
        staleWake?()
        XCTAssertEqual(model.displayMessages.map(\.text), ["Keep stable"])
    }

    func testStatusesReplaceInPlaceAndUseOnlyDeterministicCopy() throws {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        let cases: [(PetPresentationState, Bool, String)] = [
            (state(health: .connecting), false, "Connecting…"),
            (state(health: .working, turnID: "pet", petOwnsTurn: true), false, "Thinking…"),
            (state(health: .ready), false, "Ready."),
            (state(health: .needsApproval, requests: [request(.commandApproval)]), false, "Approval needed — open Activity."),
            (state(health: .needsInput, requests: [request(.userInput)]), false, "Input needed — open Activity."),
            (state(health: .needsAttention, requests: [request(.unsupported)]), false, "Attention needed — open Activity."),
            (state(health: .working, turnID: "external", petOwnsTurn: false), false, "Work in progress — open Activity."),
            (state(health: .needsFolder), false, "Choose a folder in Activity."),
            (state(health: .offline), false, "Reconnect in Activity."),
            (state(health: .error), false, "Something went wrong — open Activity."),
            (state(health: .connecting), true, "Thinking…"),
        ]

        var stableID: UUID?
        for (presentation, submitting, expected) in cases {
            model.update(presentation: presentation, isSubmittingInput: submitting)
            let status = try XCTUnwrap(model.displayMessages.first)
            stableID = stableID ?? status.id
            XCTAssertEqual(status.id, stableID)
            XCTAssertEqual(status.text, expected)
            XCTAssertEqual(model.displayMessages.count, 1)
        }
    }

    func testAttentionImmediatelyCollapsesComposition() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = ConversationSurfaceModel(
            initialPresentation: state(health: .ready),
            isSubmittingInput: false,
            scheduler: scheduler
        )
        model.activate()
        XCTAssertEqual(model.surfaceState, .composing)

        model.update(
            presentation: state(
                health: .needsApproval,
                requests: [request(.fileApproval)]
            ),
            isSubmittingInput: false
        )

        XCTAssertEqual(model.surfaceState, .passive)
        XCTAssertEqual(model.displayMessages.map(\.text), ["Approval needed — open Activity."])
    }

    func testActionEligibilityComesFromPresentationState() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)

        model.update(presentation: state(health: .ready), isSubmittingInput: false)
        XCTAssertEqual(model.eligibleAction, .send)
        model.update(
            presentation: state(health: .working, turnID: "turn", petOwnsTurn: true),
            isSubmittingInput: false
        )
        XCTAssertEqual(model.eligibleAction, .steer)
        model.update(
            presentation: state(health: .working, turnID: "turn", petOwnsTurn: true),
            isSubmittingInput: true
        )
        XCTAssertNil(model.eligibleAction)
        model.update(
            presentation: state(
                health: .working,
                turnID: "external",
                petOwnsTurn: false
            ),
            isSubmittingInput: false
        )
        XCTAssertNil(model.eligibleAction)
    }

    func testActivationCollapseUpdatesAndDisposalNeverMutateComposerDraft() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let session = PetSession(
            serviceFactory: { UnusedConversationCodexService() },
            preferencesStore: ConversationPetPreferencesStore(),
            cwd: ""
        )
        session.composerText = "seeded private draft"
        let model = ConversationSurfaceModel(session: session, scheduler: scheduler)

        model.activate()
        model.collapse()
        session.receive(
            .compatibilityError(
                threadId: nil,
                turnId: nil,
                message: "raw private operational detail"
            )
        )
        model.dispose()

        XCTAssertEqual(session.composerText, "seeded private draft")
        XCTAssertFalse(model.displayMessages.contains { $0.text.contains("raw private") })
    }

    func testUnsafeOnlyCompletedResponseUsesExactFallback() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        model.update(
            presentation: state(health: .working, turnID: "turn", responseRevision: 1),
            isSubmittingInput: false,
            responseText: "```\nprivateCode()\n```"
        )
        XCTAssertNil(response(in: model))

        model.update(
            presentation: state(health: .unknown, turnStatus: .completed, responseRevision: 1),
            isSubmittingInput: false
        )

        XCTAssertEqual(response(in: model)?.text, "Reply ready — open Activity.")
        XCTAssertEqual(response(in: model)?.finalizedAt, date(0))
    }

    func testInlineCodeOnlyCompletedResponseUsesExactFallback() {
        let unsafeResponses = [
            "Ran `git status` with bash.",
            "Started `git status but did not close the span.",
            "Finished git status` after an unmatched delimiter.",
        ]

        for unsafeResponse in unsafeResponses {
            let scheduler = ManualConversationScheduler(now: date(0))
            let model = makeModel(scheduler: scheduler)
            model.update(
                presentation: state(
                    health: .working,
                    turnID: "turn",
                    responseRevision: 1
                ),
                isSubmittingInput: false,
                responseText: unsafeResponse
            )
            XCTAssertNil(response(in: model), unsafeResponse)

            model.update(
                presentation: state(
                    health: .unknown,
                    turnStatus: .completed,
                    responseRevision: 1
                ),
                isSubmittingInput: false
            )

            XCTAssertEqual(
                response(in: model)?.text,
                ConversationExcerptPolicy.unsafeFallback,
                unsafeResponse
            )
        }
    }

    func testCompletedTurnWithoutResponseActivityDoesNotCreateFallback() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        model.update(
            presentation: state(health: .working, turnID: "turn"),
            isSubmittingInput: false
        )
        model.update(
            presentation: state(health: .unknown, turnStatus: .completed),
            isSubmittingInput: false
        )

        XCTAssertNil(response(in: model))
        XCTAssertTrue(model.displayMessages.isEmpty)
        XCTAssertTrue(scheduler.activeDeadlines.isEmpty)
    }

    func testUnsafeResponseActivityOnCompletionPublicationCreatesFallback() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        model.update(
            presentation: state(health: .working, turnID: "turn"),
            isSubmittingInput: false
        )
        model.update(
            presentation: state(
                health: .unknown,
                turnStatus: .completed,
                responseRevision: 1
            ),
            isSubmittingInput: false,
            responseText: #"{"private":true}"#
        )

        XCTAssertEqual(response(in: model)?.text, "Reply ready — open Activity.")
        XCTAssertEqual(response(in: model)?.finalizedAt, date(0))
    }

    func testAdversarialCodeLikeCompletedResponsesUseExactFallback() {
        let unsafeResponses = [
            "print(secret)",
            "password = readSecret()",
            "total += delta",
            "def reveal():",
            "function reveal() { return token; }",
            "import secrets",
            "return token",
            "value => transform(value)",
            "client.auth.readToken()\ncontinueWork()",
            #"{"token":"private","enabled":true}"#,
            #"["private", "values"]"#,
            "SELECT secret FROM credentials WHERE owner = 'alice';",
        ]

        for unsafeResponse in unsafeResponses {
            let scheduler = ManualConversationScheduler(now: date(0))
            let model = makeModel(scheduler: scheduler)
            model.update(
                presentation: state(
                    health: .working,
                    turnID: "turn",
                    responseRevision: 1
                ),
                isSubmittingInput: false,
                responseText: unsafeResponse
            )
            model.update(
                presentation: state(
                    health: .unknown,
                    turnStatus: .completed,
                    responseRevision: 1
                ),
                isSubmittingInput: false
            )

            XCTAssertEqual(
                response(in: model)?.text,
                "Reply ready — open Activity.",
                unsafeResponse
            )
        }
    }

    private func makeModel(
        scheduler: ManualConversationScheduler
    ) -> ConversationSurfaceModel {
        ConversationSurfaceModel(
            initialPresentation: state(),
            isSubmittingInput: false,
            scheduler: scheduler
        )
    }

    private func finalize(
        text: String,
        turn: String,
        revision: UInt64,
        model: ConversationSurfaceModel
    ) {
        model.update(
            presentation: state(
                health: .working,
                turnID: turn,
                responseRevision: revision
            ),
            isSubmittingInput: false,
            responseText: text
        )
        model.update(
            presentation: state(
                health: .unknown,
                turnStatus: .completed,
                responseRevision: revision
            ),
            isSubmittingInput: false
        )
    }

    private func response(
        in model: ConversationSurfaceModel
    ) -> ConversationDisplayMessage? {
        model.displayMessages.first { $0.kind == .response }
    }
}

@MainActor
private final class ManualConversationScheduler: ConversationScheduling {
    final class Cancellation: ConversationScheduledCancellation {
        var isCancelled = false
        var isFinished = false
        let onCancel: () -> Void

        init(onCancel: @escaping () -> Void) {
            self.onCancel = onCancel
        }

        func cancel() {
            guard !isCancelled, !isFinished else { return }
            isCancelled = true
            onCancel()
        }
    }

    struct Entry {
        let deadline: Date
        let action: @MainActor () -> Void
        let cancellation: Cancellation
    }

    var now: Date
    private var entries: [Entry] = []
    private(set) var allDeadlines: [Date] = []
    private(set) var scheduleCount = 0
    private(set) var cancelCount = 0
    private(set) var maximumActiveCount = 0

    init(now: Date) {
        self.now = now
    }

    var activeDeadlines: [Date] {
        entries
            .filter { !$0.cancellation.isCancelled && !$0.cancellation.isFinished }
            .map(\.deadline)
            .sorted()
    }

    var lastScheduledAction: (@MainActor () -> Void)? {
        entries.last?.action
    }

    func schedule(
        at deadline: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduledCancellation {
        scheduleCount += 1
        allDeadlines.append(deadline)
        let cancellation = Cancellation { [weak self] in self?.cancelCount += 1 }
        entries.append(Entry(deadline: deadline, action: action, cancellation: cancellation))
        maximumActiveCount = max(maximumActiveCount, activeDeadlines.count)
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

private final class UnusedConversationCodexService: CodexServing {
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

private final class ConversationPetPreferencesStore: PetPreferencesStoring, @unchecked Sendable {
    func load() -> PetPreferences { PetPreferences() }
    func save(_ preferences: PetPreferences) {}
}

private func date(_ seconds: TimeInterval) -> Date {
    Date(timeIntervalSince1970: seconds)
}

private func request(_ kind: PetPresentationRequestKind) -> PetPresentationRequest {
    PetPresentationRequest(id: .string(UUID().uuidString), kind: kind)
}

private func state(
    health: PetPresentationHealth = .unknown,
    taskID: String? = "task-1",
    turnID: String? = nil,
    petOwnsTurn: Bool = true,
    turnStatus: PetPresentationTurnStatus? = nil,
    responseRevision: UInt64 = 0,
    activeToolCount: Int = 0,
    requests: [PetPresentationRequest] = []
) -> PetPresentationState {
    PetPresentationState(
        health: health,
        taskID: taskID,
        turnID: turnID,
        petOwnsTurn: petOwnsTurn,
        turnStatus: turnStatus,
        responseRevision: responseRevision,
        activeToolCount: activeToolCount,
        pendingAttentionRequests: requests
    )
}
