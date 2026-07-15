import XCTest
@testable import DesktopPet

final class CodexEventMapperTests: XCTestCase {
    func testMapsAgentDeltaAndTurnStart() {
        XCTAssertEqual(
            CodexEventMapper.map(
                method: "item/agentMessage/delta",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turnId": .string("turn-7"),
                    "delta": .string("Hello"),
                ])
            ),
            .agentDelta(
                threadID: "thread-1",
                turnID: "turn-7",
                delta: "Hello"
            )
        )
        XCTAssertEqual(
            CodexEventMapper.map(
                method: "turn/started",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turn": .object(["id": .string("turn-7")]),
                ])
            ),
            .turnStarted(threadID: "thread-1", turnID: "turn-7")
        )
    }

    func testTurnCompletedStatusIsAuthoritative() {
        XCTAssertEqual(
            CodexEventMapper.map(
                method: "turn/completed",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turn": .object([
                        "id": .string("turn-7"),
                        "status": .string("interrupted"),
                    ]),
                ])
            ),
            .turnCompleted(
                threadID: "thread-1",
                turnID: "turn-7",
                status: .interrupted,
                message: nil
            )
        )

        XCTAssertEqual(
            CodexEventMapper.map(
                method: "turn/completed",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turn": .object([
                        "id": .string("turn-8"),
                        "status": .string("failed"),
                        "error": .object(["message": .string("boom")]),
                    ]),
                ])
            ),
            .turnCompleted(
                threadID: "thread-1",
                turnID: "turn-8",
                status: .failed,
                message: "boom"
            )
        )

        XCTAssertEqual(
            CodexEventMapper.map(
                method: "turn/completed",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turn": .object([
                        "id": .string("turn-9"),
                        "status": .string("completed"),
                    ]),
                ])
            ),
            .turnCompleted(
                threadID: "thread-1",
                turnID: "turn-9",
                status: .completed,
                message: nil
            )
        )
    }

    func testRetryingErrorAndResolvedRequestAreMapped() {
        XCTAssertEqual(
            CodexEventMapper.map(
                method: "error",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turnId": .string("turn-1"),
                    "error": .object(["message": .string("temporary failure")]),
                    "willRetry": .bool(true),
                ])
            ),
            .retryingError(
                threadID: "thread-1",
                turnID: "turn-1",
                message: "temporary failure",
                willRetry: true
            )
        )
        XCTAssertNil(
            CodexEventMapper.map(
                method: "error",
                params: .object([
                    "error": .object(["message": .string("unscoped failure")]),
                    "willRetry": .bool(false),
                ])
            )
        )
        XCTAssertEqual(
            CodexEventMapper.map(
                method: "serverRequest/resolved",
                params: .object(["requestId": .string("approval-1")])
            ),
            .requestResolved(.string("approval-1"))
        )
    }

    func testUnknownNotificationIsIgnored() {
        XCTAssertNil(
            CodexEventMapper.map(method: "future/event", params: .object(["new": .bool(true)]))
        )
    }
}
