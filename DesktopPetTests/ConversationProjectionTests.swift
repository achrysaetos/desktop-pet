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

    func testLoneLatestResponseRemainsOpaqueWithoutTransitionBeyondThirtySeconds() throws {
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
            try XCTUnwrap(projection.visibleMessages(at: start.addingTimeInterval(31)).first).opacity,
            1,
            accuracy: 0.001
        )
        XCTAssertNil(projection.nextTransition(after: start.addingTimeInterval(31)))
    }

    func testTerminalFirstResponseMaterializesAndRemainsLatest() throws {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_250)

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

        let message = try XCTUnwrap(projection.visibleMessages(at: start.addingTimeInterval(31)).first)
        XCTAssertEqual(message.text, "The completed response arrived all at once.")
        XCTAssertEqual(message.finalizedAt, start)
        XCTAssertNil(message.supersededAt)
        XCTAssertNil(projection.nextTransition(after: start.addingTimeInterval(31)))
    }

    func testFirstNonemptyTextOfResponseBMarksAAsSupersededAndResponseCRemovesA() throws {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_500)

        projection.consume(
            state(taskID: "task", turnID: "a", revision: 1),
            responseText: { "Response A." },
            now: start
        )
        projection.consume(
            state(taskID: "task", turnID: nil, revision: 1, health: .ready, turnStatus: .completed),
            responseText: { "" },
            now: start.addingTimeInterval(1)
        )
        projection.consume(
            state(taskID: "task", turnID: "b", revision: 2),
            responseText: { "Response B." },
            now: start.addingTimeInterval(2)
        )

        let afterB = projection.visibleMessages(at: start.addingTimeInterval(2))
        XCTAssertEqual(afterB.map(\.text), ["Response A.", "Response B."])
        XCTAssertEqual(afterB[0].supersededAt, start.addingTimeInterval(2))
        XCTAssertNil(afterB[1].supersededAt)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 2, health: .ready, turnStatus: .completed),
            responseText: { "" },
            now: start.addingTimeInterval(2.5)
        )
        projection.consume(
            state(taskID: "task", turnID: "c", revision: 3),
            responseText: { "Response C." },
            now: start.addingTimeInterval(3)
        )

        XCTAssertEqual(
            projection.visibleMessages(at: start.addingTimeInterval(3)).map(\.text),
            ["Response B.", "Response C."]
        )
    }

    func testSupersededPreviousResponseHoldsFadesAndExpiresWhileLatestRemains() throws {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_550)

        projection.consume(
            state(taskID: "task", turnID: "a", revision: 1),
            responseText: { "Response A." },
            now: start
        )
        projection.consume(
            state(taskID: "task", turnID: nil, revision: 1, health: .ready, turnStatus: .completed),
            responseText: { "" },
            now: start.addingTimeInterval(1)
        )
        let supersededAt = start.addingTimeInterval(2)
        projection.consume(
            state(taskID: "task", turnID: "b", revision: 2),
            responseText: { "Response B." },
            now: supersededAt
        )

        let immediate = projection.visibleMessages(at: supersededAt)
        XCTAssertEqual(immediate[0].opacity, 0.55, accuracy: 0.001)
        XCTAssertEqual(immediate[1].opacity, 1, accuracy: 0.001)
        let held = projection.visibleMessages(at: supersededAt.addingTimeInterval(8))
        XCTAssertEqual(held[0].opacity, 0.55, accuracy: 0.001)
        XCTAssertEqual(held[1].opacity, 1, accuracy: 0.001)
        let fading = projection.visibleMessages(at: supersededAt.addingTimeInterval(19))
        XCTAssertEqual(fading[0].opacity, 0.275, accuracy: 0.001)
        XCTAssertEqual(fading[1].opacity, 1, accuracy: 0.001)

        XCTAssertEqual(
            projection.visibleMessages(at: supersededAt.addingTimeInterval(30)).map(\.text),
            ["Response B."]
        )
    }

    func testExpiredResponseIsPurgedAndCannotReappearWhenTimeMovesBackward() {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_575)

        projection.consume(
            state(taskID: "task", turnID: "a", revision: 1),
            responseText: { "Response A." },
            now: start
        )
        projection.consume(
            state(taskID: "task", turnID: nil, revision: 1, health: .ready, turnStatus: .completed),
            responseText: { "" },
            now: start.addingTimeInterval(1)
        )
        let supersededAt = start.addingTimeInterval(2)
        projection.consume(
            state(taskID: "task", turnID: "b", revision: 2),
            responseText: { "Response B." },
            now: supersededAt
        )

        XCTAssertEqual(
            projection.visibleMessages(at: supersededAt.addingTimeInterval(30)).map(\.text),
            ["Response B."]
        )
        XCTAssertEqual(
            projection.visibleMessages(at: supersededAt.addingTimeInterval(10)).map(\.text),
            ["Response B."]
        )
        XCTAssertNil(projection.nextTransition(after: supersededAt.addingTimeInterval(10)))
    }

    func testStatusDoesNotEvictResponsesOrResetSupersessionTiming() {
        var projection = ConversationHistoryProjection()
        let start = Date(timeIntervalSinceReferenceDate: 2_600)

        projection.consume(
            state(taskID: "task", turnID: "a", revision: 1),
            responseText: { "Response A." },
            now: start
        )
        projection.consume(
            state(taskID: "task", turnID: nil, revision: 1, health: .ready, turnStatus: .completed),
            responseText: { "" },
            now: start.addingTimeInterval(1)
        )
        let supersededAt = start.addingTimeInterval(2)
        projection.consume(
            state(taskID: "task", turnID: "b", revision: 2),
            responseText: { "Response B." },
            now: supersededAt
        )
        projection.consume(
            state(taskID: "task", turnID: "b", revision: 2, health: .needsApproval),
            responseText: { XCTFail("Unchanged revisions must not read response text"); return "" },
            now: supersededAt.addingTimeInterval(1)
        )

        XCTAssertEqual(projection.liveStatus?.text, "Approval needed — open Settings.")
        XCTAssertEqual(
            projection.visibleMessages(at: supersededAt.addingTimeInterval(1)).map(\.text),
            ["Response A.", "Response B."]
        )
        XCTAssertEqual(
            projection.visibleMessages(at: supersededAt.addingTimeInterval(1))[0].supersededAt,
            supersededAt
        )

        projection.consume(
            state(taskID: "task", turnID: "b", revision: 2, health: .connecting),
            responseText: { XCTFail("Unchanged revisions must not read response text"); return "" },
            now: supersededAt.addingTimeInterval(2)
        )

        XCTAssertEqual(projection.liveStatus?.text, "Connecting…")
        XCTAssertEqual(
            projection.nextTransition(after: supersededAt.addingTimeInterval(2)),
            supersededAt.addingTimeInterval(8)
        )

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 2, health: .ready, turnStatus: .completed),
            responseText: { "" },
            now: supersededAt.addingTimeInterval(2.5)
        )
        projection.consume(
            state(taskID: "task", turnID: "c", revision: 3),
            responseText: { "Response C." },
            now: supersededAt.addingTimeInterval(3)
        )

        XCTAssertEqual(
            projection.visibleMessages(at: supersededAt.addingTimeInterval(3)).map(\.text),
            ["Response B.", "Response C."]
        )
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

    func testLiveStatusIsReplacedWithoutEnteringResponseHistory() throws {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 4_000)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 0, health: .connecting),
            responseText: { "" },
            now: now
        )
        let connecting = try XCTUnwrap(projection.liveStatus)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 0, health: .needsApproval),
            responseText: { XCTFail("Unchanged revisions must not read response text"); return "" },
            now: now.addingTimeInterval(1)
        )
        let attention = try XCTUnwrap(projection.liveStatus)

        XCTAssertEqual(attention.id, connecting.id)
        XCTAssertEqual(attention.text, "Approval needed — open Settings.")
        XCTAssertTrue(projection.visibleMessages(at: now).isEmpty)

        projection.consume(
            state(taskID: "task", turnID: nil, revision: 0, health: .ready),
            responseText: { "" },
            now: now.addingTimeInterval(2)
        )
        XCTAssertNil(projection.liveStatus)
    }

    func testTaskReplacementClearsThoughtsAfterShowingVerbatimStructuredReply() {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 7_000)
        let response = "https://example.com/private\n\n`let token = value`\n/path/to/report"

        projection.consume(
            state(taskID: "first", turnID: "turn", revision: 1),
            responseText: { response },
            now: now
        )
        XCTAssertEqual(
            projection.visibleMessages(at: now).map(\.text),
            [response]
        )

        projection.consume(
            state(taskID: "second", turnID: nil, revision: 1, health: .ready),
            responseText: { "" },
            now: now.addingTimeInterval(1)
        )
        XCTAssertTrue(projection.visibleMessages(at: now.addingTimeInterval(1)).isEmpty)
    }

    func testResponseLongerThanExcerptBudgetIsPreservedVerbatim() {
        var projection = ConversationHistoryProjection()
        let now = Date(timeIntervalSinceReferenceDate: 7_500)
        let response = String(repeating: "long reply paragraph ", count: 40)
            + "\n\nfinal line with \u{1F9D1}\u{1F3FD}\u{200D}\u{1F4BB}"

        projection.consume(
            state(taskID: "task", turnID: "turn", revision: 1),
            responseText: { response },
            now: now
        )

        let message = projection.visibleMessages(at: now).first
        XCTAssertEqual(message?.text, response)
        XCTAssertGreaterThan(response.utf8.count, 512)
        XCTAssertGreaterThan(response.count, 180)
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
