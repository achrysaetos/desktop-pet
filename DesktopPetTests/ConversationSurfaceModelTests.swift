import XCTest
@testable import DesktopPet

@MainActor
final class ConversationSurfaceModelTests: XCTestCase {
    func testHydrationIsSilent() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = ConversationSurfaceModel(
            initialPresentation: state(health: .needsApproval),
            isSubmittingInput: false,
            scheduler: scheduler
        )

        XCTAssertTrue(model.displayMessages.isEmpty)
        XCTAssertEqual(model.surfaceState, .hidden)
        XCTAssertEqual(scheduler.scheduleCount, 0)
    }

    func testDistinctAssistantItemsStaySegmentedAndEachKeepsStableID() throws {
        let model = makeModel()
        model.receive(.assistantDelta(turnID: "turn", itemID: "one", delta: "First reply."))
        let firstID = try XCTUnwrap(model.displayMessages.last?.id)
        model.receive(.assistantDelta(turnID: "turn", itemID: "two", delta: "Second reply."))
        let secondID = try XCTUnwrap(model.displayMessages.last?.id)
        model.receive(.assistantDelta(turnID: "turn", itemID: "one", delta: " More."))

        XCTAssertEqual(model.displayMessages.map(\.text), ["First reply.", "Second reply."])
        XCTAssertEqual(model.displayMessages.map(\.id), [firstID, secondID])
    }

    func testDeltasCoalesceFor250MillisecondsThenCompletionFinalizes() throws {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: "First"))
        let id = try XCTUnwrap(model.displayMessages.first?.id)
        scheduler.now = date(0.1)
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: " reply."))

        XCTAssertEqual(model.displayMessages.first?.text, "First")
        XCTAssertEqual(scheduler.activeDeadlines, [date(0.25)])
        scheduler.advance(to: date(0.25))
        XCTAssertEqual(model.displayMessages.first?.text, "First reply.")
        XCTAssertEqual(model.displayMessages.first?.id, id)

        model.receive(.assistantCompleted(turnID: "turn", itemID: "item"))
        XCTAssertEqual(model.displayMessages.first?.finalizedAt, date(0.25))
    }

    func testUnsafeStreamingItemStaysSilentUntilCompletionFallback() {
        let model = makeModel()

        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: "Run `git status`."))
        XCTAssertTrue(model.displayMessages.isEmpty)

        model.receive(.assistantCompleted(turnID: "turn", itemID: "item"))
        XCTAssertEqual(model.displayMessages.first?.text, ConversationExcerptPolicy.unsafeFallback)
        XCTAssertNotNil(model.displayMessages.first?.finalizedAt)
    }

    func testUnsafeCompletionReplacesStaleSafeBubbleWithFallback() {
        let model = makeModel()
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: "Open"))
        model.receive(
            .assistantDelta(
                turnID: "turn",
                itemID: "item",
                delta: " /Users/private/file"
            )
        )

        model.receive(.assistantCompleted(turnID: "turn", itemID: "item"))

        XCTAssertEqual(model.displayMessages.map(\.text), [ConversationExcerptPolicy.unsafeFallback])
        XCTAssertNotNil(model.displayMessages.first?.finalizedAt)
    }

    func testSafeParagraphAfterUnsafePrefixUsesTheSameItemEntry() throws {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        model.receive(
            .assistantDelta(
                turnID: "turn",
                itemID: "item",
                delta: "Open /Users/private/file"
            )
        )
        XCTAssertTrue(model.displayMessages.isEmpty)

        model.receive(
            .assistantDelta(
                turnID: "turn",
                itemID: "item",
                delta: "\n\nA safe paragraph."
            )
        )
        let id = try XCTUnwrap(model.displayMessages.first?.id)
        scheduler.now = date(0.25)
        model.receive(
            .assistantDelta(
                turnID: "turn",
                itemID: "item",
                delta: "\n\nAnother safe paragraph."
            )
        )

        XCTAssertEqual(model.displayMessages.first?.id, id)
        XCTAssertEqual(model.displayMessages.first?.text, "A safe paragraph.\n\nAnother safe paragraph.")
    }

    func testItemCompletionAppliesPendingCoalescedDeltaBeforeFinalizing() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: "First"))
        scheduler.now = date(0.1)
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: " reply."))

        model.receive(.assistantCompleted(turnID: "turn", itemID: "item"))

        XCTAssertEqual(model.displayMessages.first?.text, "First reply.")
        XCTAssertEqual(model.displayMessages.first?.finalizedAt, date(0.1))
        XCTAssertTrue(scheduler.activeDeadlines.isEmpty)
    }

    func testTurnCompletionFinalizesEveryOpenAssistantItem() {
        let model = makeModel()
        model.receive(.assistantDelta(turnID: "turn", itemID: "one", delta: "One."))
        model.receive(.assistantDelta(turnID: "turn", itemID: "two", delta: "Two."))

        model.receive(.turnCompleted(turnID: "turn"))

        XCTAssertTrue(model.displayMessages.allSatisfy { $0.finalizedAt != nil })
    }

    func testTurnCompletionAppliesPendingDeltaAsFallbackFinalization() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: "First"))
        scheduler.now = date(0.1)
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: " reply."))

        model.receive(.turnCompleted(turnID: "turn"))

        XCTAssertEqual(model.displayMessages.first?.text, "First reply.")
        XCTAssertEqual(model.displayMessages.first?.finalizedAt, date(0.1))
    }

    func testFourthEntryImmediatelyEvictsOldestAndEntriesDoNotAgeOut() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        for index in 1...4 {
            model.receive(.assistantDelta(turnID: "turn", itemID: "item-\(index)", delta: "Reply \(index)."))
            model.receive(.assistantCompleted(turnID: "turn", itemID: "item-\(index)"))
        }

        XCTAssertEqual(model.displayMessages.map(\.text), ["Reply 2.", "Reply 3.", "Reply 4."])
        scheduler.advance(to: date(10_000))
        XCTAssertEqual(model.displayMessages.map(\.text), ["Reply 2.", "Reply 3.", "Reply 4."])
        XCTAssertTrue(scheduler.activeDeadlines.isEmpty)
    }

    func testConfirmedReplacementClearsProjectionAndStaleCoalescerIsHarmless() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: "First"))
        scheduler.now = date(0.1)
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: " reply."))
        let staleCallback = scheduler.lastScheduledAction

        model.update(presentation: state(taskID: "replacement"), isSubmittingInput: false)
        staleCallback?()

        XCTAssertTrue(model.displayMessages.isEmpty)
        XCTAssertTrue(scheduler.activeDeadlines.isEmpty)
    }

    func testReplacementAfterTransientNilClearsProjection() {
        let model = makeModel()
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: "Old reply."))
        model.update(presentation: state(taskID: nil), isSubmittingInput: false)
        model.update(presentation: state(taskID: "replacement"), isSubmittingInput: false)

        XCTAssertTrue(model.displayMessages.isEmpty)
    }

    func testActionEligibilityRetainsTaskAndTurnPredicates() {
        let model = makeModel()

        model.update(presentation: state(health: .ready, taskID: nil), isSubmittingInput: false)
        XCTAssertNil(model.eligibleAction)
        model.update(presentation: state(health: .ready, taskID: "task"), isSubmittingInput: false)
        XCTAssertEqual(model.eligibleAction, .send)
        model.update(
            presentation: state(health: .unknown, taskID: "task", turnID: "turn", petOwnsTurn: true),
            isSubmittingInput: false
        )
        XCTAssertEqual(model.eligibleAction, .steer)
        model.update(
            presentation: state(health: .working, taskID: "task", turnID: nil, petOwnsTurn: true),
            isSubmittingInput: false
        )
        XCTAssertNil(model.eligibleAction)
    }

    func testOnlyActionableStatusesReplaceInPlaceResolveAndCountTowardCap() throws {
        let model = makeModel()
        model.receive(.assistantDelta(turnID: "turn", itemID: "one", delta: "One."))
        model.receive(.assistantCompleted(turnID: "turn", itemID: "one"))
        model.update(
            presentation: state(health: .needsApproval, requests: [request(.commandApproval)]),
            isSubmittingInput: false
        )
        let statusID = try XCTUnwrap(model.displayMessages.last?.id)
        model.update(
            presentation: state(health: .needsInput, requests: [request(.userInput)]),
            isSubmittingInput: false
        )
        XCTAssertEqual(model.displayMessages.last?.id, statusID)
        XCTAssertEqual(model.displayMessages.last?.text, "Input needed — open Activity.")

        model.receive(.assistantDelta(turnID: "turn", itemID: "two", delta: "Two."))
        model.receive(.assistantCompleted(turnID: "turn", itemID: "two"))
        model.receive(.assistantDelta(turnID: "turn", itemID: "three", delta: "Three."))
        XCTAssertEqual(model.displayMessages.count, 3)
        XCTAssertTrue(model.displayMessages.contains { $0.id == statusID })

        model.update(presentation: state(health: .ready), isSubmittingInput: false)
        XCTAssertEqual(model.displayMessages.count, 2)
    }

    func testDisposalCancelsOnlyCoalescingWakeAndMakesStaleCallbackHarmless() {
        let scheduler = ManualConversationScheduler(now: date(0))
        let model = makeModel(scheduler: scheduler)
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: "First"))
        scheduler.now = date(0.1)
        model.receive(.assistantDelta(turnID: "turn", itemID: "item", delta: " reply."))
        let staleCallback = scheduler.lastScheduledAction

        model.dispose()
        staleCallback?()

        XCTAssertEqual(scheduler.cancelCount, 1)
        XCTAssertEqual(model.displayMessages.first?.text, "First")
    }

    private func makeModel(
        scheduler: ManualConversationScheduler = ManualConversationScheduler(now: date(0))
    ) -> ConversationSurfaceModel {
        ConversationSurfaceModel(
            initialPresentation: state(),
            isSubmittingInput: false,
            scheduler: scheduler
        )
    }
}

@MainActor
private final class ManualConversationScheduler: ConversationScheduling {
    final class Cancellation: ConversationScheduledCancellation {
        var isCancelled = false
        var isFinished = false
        let onCancel: () -> Void

        init(onCancel: @escaping () -> Void) { self.onCancel = onCancel }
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
    private(set) var scheduleCount = 0
    private(set) var cancelCount = 0

    init(now: Date) { self.now = now }

    var activeDeadlines: [Date] {
        entries.filter { !$0.cancellation.isCancelled && !$0.cancellation.isFinished }.map(\.deadline).sorted()
    }

    var lastScheduledAction: (@MainActor () -> Void)? { entries.last?.action }

    func schedule(at deadline: Date, action: @escaping @MainActor () -> Void) -> any ConversationScheduledCancellation {
        scheduleCount += 1
        let cancellation = Cancellation { [weak self] in self?.cancelCount += 1 }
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

private func date(_ seconds: TimeInterval) -> Date { Date(timeIntervalSince1970: seconds) }

private func request(_ kind: PetPresentationRequestKind) -> PetPresentationRequest {
    PetPresentationRequest(id: .string(UUID().uuidString), kind: kind)
}

private func state(
    health: PetPresentationHealth = .unknown,
    taskID: String? = "task",
    turnID: String? = nil,
    petOwnsTurn: Bool = true,
    requests: [PetPresentationRequest] = []
) -> PetPresentationState {
    PetPresentationState(
        health: health,
        taskID: taskID,
        turnID: turnID,
        petOwnsTurn: petOwnsTurn,
        turnStatus: nil,
        responseRevision: 0,
        activeToolCount: 0,
        pendingAttentionRequests: requests
    )
}
