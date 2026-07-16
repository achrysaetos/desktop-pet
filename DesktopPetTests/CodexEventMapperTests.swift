import XCTest
@testable import DesktopPet

final class CodexEventMapperTests: XCTestCase {
    func testMapsAgentDeltaAndTurnStart() throws {
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "item/agentMessage/delta",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turnId": .string("turn-1"),
                    "itemId": .string("item-1"),
                    "delta": .string("Hello"),
                ])
            ),
            .agentDelta("Hello")
        )
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "turn/started",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turn": .object(["id": .string("turn-7")]),
                ])
            ),
            .turnStarted("turn-7")
        )
    }

    func testTurnCompletedStatusIsAuthoritative() throws {
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "turn/completed",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turn": .object([
                        "id": .string("turn-7"),
                        "status": .string("interrupted"),
                    ]),
                ])
            ),
            .turnCompleted(id: "turn-7", status: .interrupted, message: nil)
        )

        XCTAssertEqual(
            try CodexEventMapper.map(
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
            .turnCompleted(id: "turn-8", status: .failed, message: "boom")
        )

        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "turn/completed",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turn": .object([
                        "id": .string("turn-9"),
                        "status": .string("completed"),
                    ]),
                ])
            ),
            .turnCompleted(id: "turn-9", status: .completed, message: nil)
        )
    }

    func testMapsValidItemLifecycleNotifications() throws {
        let item: JSONValue = .object([
            "id": .string("item-1"),
            "type": .string("agentMessage"),
            "text": .string("Hello"),
        ])
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "item/started",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turnId": .string("turn-1"),
                    "startedAtMs": .number(1),
                    "item": item,
                ])
            ),
            .itemStarted(item)
        )
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "item/completed",
                params: .object([
                    "threadId": .string("thread-1"),
                    "turnId": .string("turn-1"),
                    "completedAtMs": .number(2),
                    "item": item,
                ])
            ),
            .itemCompleted(item)
        )
    }

    func testRetryingErrorAndResolvedRequestAreMapped() throws {
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "error",
                params: .object([
                    "error": .object(["message": .string("temporary failure")]),
                    "willRetry": .bool(true),
                    "threadId": .string("thread-1"),
                    "turnId": .string("turn-1"),
                ])
            ),
            .retryingError(message: "temporary failure", willRetry: true)
        )
        XCTAssertEqual(
            try CodexEventMapper.map(
                method: "serverRequest/resolved",
                params: .object([
                    "threadId": .string("thread-1"),
                    "requestId": .string("approval-1"),
                ])
            ),
            .requestResolved(.string("approval-1"))
        )
    }

    func testMalformedKnownNotificationsThrow() {
        let malformed: [(String, JSONValue)] = [
            ("turn/started", .object(["turn": .object(["id": .string("turn")])])),
            ("item/agentMessage/delta", .object(["delta": .string("text")])),
            ("item/started", .object(["item": .object(["id": .string("item")])])),
            ("item/completed", .object(["item": .object(["id": .string("item")])])),
            (
                "turn/completed",
                .object([
                    "turn": .object([
                        "id": .string("turn"),
                        "status": .string("completed"),
                    ]),
                ])
            ),
            (
                "error",
                .object([
                    "error": .object(["message": .string("failure")]),
                    "willRetry": .bool(false),
                ])
            ),
            (
                "serverRequest/resolved",
                .object([
                    "threadId": .string("thread"),
                    "requestId": .number(Double(Int64.max)),
                ])
            ),
        ]

        for (method, params) in malformed {
            XCTAssertThrowsError(try CodexEventMapper.map(method: method, params: params))
        }
    }

    func testUnknownNotificationIsIgnored() throws {
        XCTAssertNil(
            try CodexEventMapper.map(method: "future/event", params: .object(["new": .bool(true)]))
        )
    }
}
