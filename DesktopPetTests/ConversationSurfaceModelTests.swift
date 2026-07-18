import XCTest
@testable import DesktopPet

@MainActor
final class ConversationSurfaceModelTests: XCTestCase {
    func testActivationAndCollapseMoveBetweenHiddenPassiveAndComposing() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 5_000)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        XCTAssertEqual(model.state, .hidden)

        model.consume(
            presentation(
                health: .working,
                turnID: "turn",
                responseRevision: 1
            ),
            responseText: { "A quiet thought." }
        )
        XCTAssertEqual(model.state, .passive)

        model.activate()
        XCTAssertEqual(model.state, .composing)

        model.collapse()
        XCTAssertEqual(model.state, .passive)
    }

    func testOnlySupersededPreviousResponseSchedulesAndDisposalCancelsTransition() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 6_000)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        model.consume(
            presentation(health: .working, turnID: "turn", responseRevision: 1),
            responseText: { "A final thought." }
        )
        model.consume(
            presentation(
                health: .ready,
                turnID: nil,
                responseRevision: 1,
                turnStatus: .completed
            ),
            responseText: { "" }
        )
        XCTAssertEqual(scheduler.activeCount, 0)

        model.consume(
            presentation(health: .working, turnID: "next-turn", responseRevision: 2),
            responseText: { "A newer thought." }
        )
        XCTAssertEqual(scheduler.activeCount, 1)

        model.consume(
            presentation(
                health: .needsApproval,
                turnID: "next-turn",
                responseRevision: 2
            ),
            responseText: { "" }
        )
        XCTAssertEqual(model.liveStatus?.text, "Approval needed — open Settings.")
        XCTAssertEqual(scheduler.activeCount, 1)
        XCTAssertEqual(scheduler.cancelCount, 1)

        model.dispose()
        XCTAssertEqual(scheduler.activeCount, 0)
        XCTAssertEqual(scheduler.cancelCount, 2)
    }

    func testTerminalFirstResponseDoesNotScheduleExpiration() {
        let scheduler = TestConversationScheduler(
            now: Date(timeIntervalSinceReferenceDate: 7_000)
        )
        let model = ConversationSurfaceModel(scheduler: scheduler)

        model.consume(
            presentation(
                health: .ready,
                turnID: nil,
                responseRevision: 1,
                turnStatus: .completed
            ),
            responseText: { "A terminal response." }
        )

        XCTAssertEqual(scheduler.activeCount, 0)
    }

    private func presentation(
        health: PetPresentationHealth,
        turnID: String?,
        responseRevision: UInt64,
        turnStatus: PetPresentationTurnStatus? = nil
    ) -> PetPresentationState {
        PetPresentationState(
            health: health,
            taskID: "task",
            turnID: turnID,
            petOwnsTurn: turnID != nil,
            turnStatus: turnStatus,
            responseRevision: responseRevision,
            activeToolCount: 0,
            pendingAttentionRequests: []
        )
    }
}

@MainActor
private final class TestConversationScheduler: ConversationScheduling {
    var now: Date
    private(set) var activeCount = 0
    private(set) var cancelCount = 0

    init(now: Date) {
        self.now = now
    }

    func schedule(
        at date: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduleCancellation {
        activeCount += 1
        return TestConversationCancellation { [weak self] in
            guard let self else { return }
            activeCount -= 1
            cancelCount += 1
        }
    }
}

@MainActor
private final class TestConversationCancellation: ConversationScheduleCancellation {
    private var onCancel: (() -> Void)?

    init(onCancel: @escaping () -> Void) {
        self.onCancel = onCancel
    }

    func cancel() {
        onCancel?()
        onCancel = nil
    }
}
