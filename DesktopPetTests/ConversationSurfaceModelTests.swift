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

    func testReschedulingAndDisposalLeaveOnlyOneTransitionActive() {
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
        XCTAssertEqual(scheduler.activeCount, 1)

        model.consume(
            presentation(
                health: .needsApproval,
                turnID: nil,
                responseRevision: 1,
                turnStatus: .completed
            ),
            responseText: { "" }
        )
        XCTAssertEqual(scheduler.activeCount, 1)
        XCTAssertEqual(scheduler.cancelCount, 1)

        model.dispose()
        XCTAssertEqual(scheduler.activeCount, 0)
        XCTAssertEqual(scheduler.cancelCount, 2)
    }

    func testTerminalFirstResponseSchedulesItsExpiration() {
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

        XCTAssertEqual(scheduler.activeCount, 1)
    }

    func testScheduledRefreshPurgesExpiredMessagesAndHidesSurface() {
        let start = Date(timeIntervalSinceReferenceDate: 7_500)
        let scheduler = TestConversationScheduler(now: start)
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

        XCTAssertEqual(model.state, .passive)
        XCTAssertEqual(model.messages.count, 1)

        scheduler.advance(to: start.addingTimeInterval(30))

        XCTAssertEqual(model.state, .hidden)
        XCTAssertTrue(model.messages.isEmpty)
        XCTAssertEqual(scheduler.activeCount, 0)
        XCTAssertEqual(scheduler.nowReadCount, 1)
    }

    func testTaskChangeClearsPresentedMessagesAndScheduledTransition() {
        let start = Date(timeIntervalSinceReferenceDate: 7_600)
        let scheduler = TestConversationScheduler(now: start)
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
        model.consume(
            PetPresentationState(
                health: .ready,
                taskID: "another-task",
                turnID: nil,
                petOwnsTurn: false,
                turnStatus: nil,
                responseRevision: 1,
                activeToolCount: 0,
                pendingAttentionRequests: []
            ),
            responseText: { XCTFail("Unchanged revisions must not read response text"); return "" }
        )

        XCTAssertEqual(model.state, .hidden)
        XCTAssertTrue(model.messages.isEmpty)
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
    private var currentNow: Date
    private(set) var nowReadCount = 0
    private(set) var cancelCount = 0
    private var scheduled: [UUID: (date: Date, action: @MainActor () -> Void)] = [:]

    var now: Date {
        nowReadCount += 1
        return currentNow
    }

    var activeCount: Int { scheduled.count }

    init(now: Date) {
        currentNow = now
    }

    func schedule(
        at date: Date,
        action: @escaping @MainActor () -> Void
    ) -> any ConversationScheduleCancellation {
        let id = UUID()
        scheduled[id] = (date, action)
        return TestConversationCancellation { [weak self] in
            guard let self else { return }
            if scheduled.removeValue(forKey: id) != nil {
                cancelCount += 1
            }
        }
    }

    func advance(to date: Date) {
        currentNow = date
        nowReadCount = 0
        while let due = scheduled.min(by: { $0.value.date < $1.value.date }),
              due.value.date <= date
        {
            scheduled.removeValue(forKey: due.key)
            due.value.action()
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
