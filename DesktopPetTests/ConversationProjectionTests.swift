import XCTest
@testable import DesktopPet

final class ConversationProjectionTests: XCTestCase {
    func testStreamingRevisionsUpdateOneStableMessage() throws {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 1_000)
        var reads = 0

        projection.consume(
            state(taskID: "task", turnID: "turn", revision: 1),
            responseText: {
                reads += 1
                return "The first part"
            },
            now: now
        )
        let initial = try XCTUnwrap(projection.visibleMessages(at: now).first)

        projection.consume(
            state(taskID: "task", turnID: "turn", revision: 2),
            responseText: {
                reads += 1
                return "The first part is complete."
            },
            now: now.addingTimeInterval(0.25)
        )
        let updated = try XCTUnwrap(
            projection.visibleMessages(at: now.addingTimeInterval(0.25)).first
        )

        XCTAssertEqual(updated.id, initial.id)
        XCTAssertEqual(updated.text, "The first part is complete.")
        XCTAssertEqual(projection.visibleMessages(at: now).count, 1)
        XCTAssertEqual(reads, 2)
    }

    func testFinalizedMessageHoldsFadesAndExpires() throws {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_000)

        projection.consume(
            state(taskID: "task", turnID: "turn", revision: 1),
            responseText: { "A completed response." },
            now: start
        )
        projection.consume(
            state(
                taskID: "task",
                turnID: nil,
                revision: 1,
                health: .ready,
                turnStatus: .completed
            ),
            responseText: { XCTFail("Unchanged revisions must not read response text"); return "" },
            now: start.addingTimeInterval(1)
        )

        XCTAssertEqual(
            projection.nextTransition(after: start.addingTimeInterval(2)),
            start.addingTimeInterval(9)
        )
        XCTAssertEqual(
            projection.nextTransition(after: start.addingTimeInterval(10)),
            start.addingTimeInterval(10.25)
        )

        XCTAssertEqual(
            try XCTUnwrap(projection.visibleMessages(at: start.addingTimeInterval(9)).first).opacity,
            1,
            accuracy: 0.001
        )
        XCTAssertLessThan(
            try XCTUnwrap(projection.visibleMessages(at: start.addingTimeInterval(20)).first).opacity,
            1
        )
        XCTAssertTrue(projection.visibleMessages(at: start.addingTimeInterval(31)).isEmpty)
    }

    func testPurgeRemovesExpiredBackingMessages() {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_200)

        projection.consume(
            state(taskID: "task", turnID: "turn", revision: 1),
            responseText: { "A completed response." },
            now: start
        )
        projection.consume(
            state(
                taskID: "task",
                turnID: nil,
                revision: 1,
                health: .ready,
                turnStatus: .completed
            ),
            responseText: { "" },
            now: start
        )

        XCTAssertEqual(projection.purgeExpired(at: start.addingTimeInterval(29.999)), 0)
        XCTAssertEqual(projection.purgeExpired(at: start.addingTimeInterval(30)), 1)
        XCTAssertEqual(projection.purgeExpired(at: start.addingTimeInterval(31)), 0)
        XCTAssertTrue(projection.visibleMessages(at: start.addingTimeInterval(31)).isEmpty)
        XCTAssertNil(projection.nextTransition(after: start.addingTimeInterval(31)))
    }

    func testFirstConsumedTerminalResponseFinalizesAndExpiresAfterThirtySeconds() throws {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_500)

        projection.consume(
            state(
                taskID: "task",
                turnID: nil,
                revision: 1,
                health: .ready,
                turnStatus: .completed
            ),
            responseText: { "The completed response arrived all at once." },
            now: start
        )

        XCTAssertEqual(
            try XCTUnwrap(
                projection.visibleMessages(at: start.addingTimeInterval(1)).first
            ).text,
            "The completed response arrived all at once."
        )
        XCTAssertEqual(
            projection.nextTransition(after: start.addingTimeInterval(1)),
            start.addingTimeInterval(8)
        )
        XCTAssertTrue(projection.visibleMessages(at: start.addingTimeInterval(30)).isEmpty)
    }

    func testResponseFirstObservedInTerminalUpdateStillExpires() throws {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_550)

        projection.consume(
            state(taskID: "task", turnID: "turn", revision: 0),
            responseText: { "" },
            now: start
        )
        projection.consume(
            state(
                taskID: "task",
                turnID: nil,
                revision: 1,
                health: .ready,
                turnStatus: .completed
            ),
            responseText: { "The completed response arrived all at once." },
            now: start.addingTimeInterval(1)
        )

        XCTAssertEqual(
            try XCTUnwrap(
                projection.visibleMessages(at: start.addingTimeInterval(2)).first
            ).text,
            "The completed response arrived all at once."
        )
        XCTAssertTrue(projection.visibleMessages(at: start.addingTimeInterval(31)).isEmpty)
    }

    func testDuplicateTerminalSnapshotsDoNotRestartTerminalFirstExpiration() {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_600)
        let terminal = state(
            taskID: "task",
            turnID: nil,
            revision: 1,
            health: .ready,
            turnStatus: .completed
        )

        projection.consume(
            terminal,
            responseText: { "A terminal response." },
            now: start
        )
        projection.consume(
            terminal,
            responseText: { XCTFail("Unchanged revisions must not read response text"); return "" },
            now: start.addingTimeInterval(10)
        )

        XCTAssertTrue(projection.visibleMessages(at: start.addingTimeInterval(30)).isEmpty)
    }

    func testEmptyChangedTerminalResponseDoesNotFinalizeAnOlderUntrackedResponse() {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_700)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 1),
            responseText: { "An older untracked response." },
            now: start
        )
        projection.consume(
            state(
                taskID: "task",
                turnID: nil,
                revision: 2,
                health: .ready,
                turnStatus: .completed
            ),
            responseText: { "" },
            now: start.addingTimeInterval(1)
        )

        XCTAssertEqual(projection.nextTransition(after: start.addingTimeInterval(2)), nil)
        XCTAssertEqual(
            projection.visibleMessages(at: start.addingTimeInterval(31)).map(\.text),
            ["An older untracked response."]
        )
    }

    func testUnchangedTerminalSnapshotDoesNotFinalizeAnOlderUntrackedResponse() {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_800)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 1),
            responseText: { "An older untracked response." },
            now: start
        )
        projection.consume(
            state(
                taskID: "task",
                turnID: nil,
                revision: 1,
                health: .ready,
                turnStatus: .completed
            ),
            responseText: { XCTFail("Unchanged revisions must not read response text"); return "" },
            now: start.addingTimeInterval(1)
        )

        XCTAssertEqual(projection.nextTransition(after: start.addingTimeInterval(2)), nil)
        XCTAssertEqual(
            projection.visibleMessages(at: start.addingTimeInterval(31)).map(\.text),
            ["An older untracked response."]
        )
    }

    func testKeepsThreeThoughtsAndDimsOlderMessages() {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 3_000)

        for index in 1...4 {
            let revision = UInt64(index)
            let instant = start.addingTimeInterval(Double(index))
            projection.consume(
                state(taskID: "task", turnID: "turn-\(index)", revision: revision),
                responseText: { "Reply \(index)." },
                now: instant
            )
            projection.consume(
                state(
                    taskID: "task",
                    turnID: nil,
                    revision: revision,
                    health: .ready,
                    turnStatus: .completed
                ),
                responseText: { "" },
                now: instant
            )
        }

        let visible = projection.visibleMessages(at: start.addingTimeInterval(5))
        XCTAssertEqual(visible.map(\.text), ["Reply 2.", "Reply 3.", "Reply 4."])
        XCTAssertEqual(visible.map(\.opacity), [0.28, 0.55, 1.0])
    }

    func testTransientStatusIsReplacedInsteadOfAccumulated() throws {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 4_000)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 0, health: .connecting),
            responseText: { "" },
            now: now
        )
        let connecting = try XCTUnwrap(projection.visibleMessages(at: now).first)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 0, health: .needsApproval),
            responseText: { XCTFail("Unchanged revisions must not read response text"); return "" },
            now: now.addingTimeInterval(1)
        )
        let attention = try XCTUnwrap(
            projection.visibleMessages(at: now.addingTimeInterval(1)).first
        )

        XCTAssertEqual(attention.id, connecting.id)
        XCTAssertEqual(attention.text, "Approval needed — open Settings.")
        XCTAssertEqual(projection.visibleMessages(at: now).count, 1)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 0, health: .ready),
            responseText: { "" },
            now: now.addingTimeInterval(2)
        )
        XCTAssertTrue(projection.visibleMessages(at: now.addingTimeInterval(2)).isEmpty)
    }

    func testTaskReplacementClearsThoughtsAndUnsafeOnlyResponseUsesFallback() {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 7_000)

        projection.consume(
            state(taskID: "first", turnID: "turn", revision: 1),
            responseText: { "https://example.com/private" },
            now: now
        )
        XCTAssertEqual(
            projection.visibleMessages(at: now).map(\.text),
            ["Reply ready — open Activity."]
        )

        projection.consume(
            state(taskID: "second", turnID: nil, revision: 1, health: .ready),
            responseText: { "" },
            now: now.addingTimeInterval(1)
        )
        XCTAssertTrue(projection.visibleMessages(at: now.addingTimeInterval(1)).isEmpty)
    }

    func testTaskReplacementWithUnchangedRevisionDoesNotRereadResponse() {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 8_000)
        var reads = 0

        projection.consume(
            state(taskID: "first", turnID: "turn", revision: 1),
            responseText: {
                reads += 1
                return "First task response."
            },
            now: now
        )
        projection.consume(
            state(taskID: "second", turnID: nil, revision: 1, health: .ready),
            responseText: {
                reads += 1
                return "Stale first task response."
            },
            now: now.addingTimeInterval(1)
        )

        XCTAssertEqual(reads, 1)
        XCTAssertTrue(projection.visibleMessages(at: now.addingTimeInterval(1)).isEmpty)
    }

    func testTaskLossAndRestorationWithUnchangedRevisionDoesNotRereadResponse() {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 8_100)
        var reads = 0

        projection.consume(
            state(taskID: "first", turnID: "turn", revision: 1),
            responseText: {
                reads += 1
                return "First task response."
            },
            now: now
        )
        projection.consume(
            state(taskID: nil, turnID: nil, revision: 1, health: .ready),
            responseText: {
                reads += 1
                return "Stale first task response."
            },
            now: now.addingTimeInterval(1)
        )
        projection.consume(
            state(taskID: "first", turnID: nil, revision: 1, health: .ready),
            responseText: {
                reads += 1
                return "Stale first task response."
            },
            now: now.addingTimeInterval(2)
        )
        projection.consume(
            state(taskID: nil, turnID: nil, revision: 1, health: .ready),
            responseText: {
                reads += 1
                return "Stale first task response."
            },
            now: now.addingTimeInterval(3)
        )
        projection.consume(
            state(taskID: "second", turnID: nil, revision: 1, health: .ready),
            responseText: {
                reads += 1
                return "Stale first task response."
            },
            now: now.addingTimeInterval(4)
        )

        XCTAssertEqual(reads, 1)
        XCTAssertTrue(projection.visibleMessages(at: now.addingTimeInterval(4)).isEmpty)
    }

    func testChangedRevisionAfterTaskReplacementIsReadExactlyOnce() {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 8_200)
        var reads = 0

        projection.consume(
            state(taskID: "first", turnID: "turn", revision: 1),
            responseText: {
                reads += 1
                return "First task response."
            },
            now: now
        )
        projection.consume(
            state(taskID: "second", turnID: nil, revision: 1, health: .ready),
            responseText: {
                reads += 1
                return "Stale first task response."
            },
            now: now.addingTimeInterval(1)
        )
        projection.consume(
            state(taskID: "second", turnID: "turn", revision: 2),
            responseText: {
                reads += 1
                return "Second task response."
            },
            now: now.addingTimeInterval(2)
        )
        projection.consume(
            state(taskID: "second", turnID: "turn", revision: 2),
            responseText: {
                reads += 1
                return "Second task response."
            },
            now: now.addingTimeInterval(3)
        )

        XCTAssertEqual(reads, 2)
        XCTAssertEqual(
            projection.visibleMessages(at: now.addingTimeInterval(3)).map(\.text),
            ["Second task response."]
        )
    }

    private func state(
        taskID: String?,
        turnID: String?,
        revision: UInt64,
        health: PetPresentationHealth = .working,
        turnStatus: PetPresentationTurnStatus? = nil
    ) -> PetPresentationState {
        PetPresentationState(
            health: health,
            taskID: taskID,
            turnID: turnID,
            petOwnsTurn: turnID != nil,
            turnStatus: turnStatus,
            responseRevision: revision,
            activeToolCount: 0,
            pendingAttentionRequests: []
        )
    }
}
