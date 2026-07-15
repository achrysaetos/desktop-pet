import XCTest
@testable import DesktopPet

final class CodexEventMapperTests: XCTestCase {
    func testMapsAgentDeltaAndTurnStart() {
        XCTAssertEqual(
            CodexEventMapper.map(
                method: "item/agentMessage/delta",
                params: .object(["delta": .string("Hello")])
            ),
            .agentDelta("Hello")
        )
        XCTAssertEqual(
            CodexEventMapper.map(
                method: "turn/started",
                params: .object(["turn": .object(["id": .string("turn-7")])])
            ),
            .turnStarted("turn-7")
        )
    }

    func testTurnCompletedStatusIsAuthoritative() {
        XCTAssertEqual(
            CodexEventMapper.map(
                method: "turn/completed",
                params: .object([
                    "turn": .object([
                        "id": .string("turn-7"),
                        "status": .string("interrupted"),
                    ]),
                ])
            ),
            .turnCompleted(id: "turn-7", status: .interrupted, message: nil)
        )

        XCTAssertEqual(
            CodexEventMapper.map(
                method: "turn/completed",
                params: .object([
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
            CodexEventMapper.map(
                method: "turn/completed",
                params: .object([
                    "turn": .object([
                        "id": .string("turn-9"),
                        "status": .string("completed"),
                    ]),
                ])
            ),
            .turnCompleted(id: "turn-9", status: .completed, message: nil)
        )
    }

    func testRetryingErrorAndResolvedRequestAreMapped() {
        XCTAssertEqual(
            CodexEventMapper.map(
                method: "error",
                params: .object([
                    "error": .object(["message": .string("temporary failure")]),
                    "willRetry": .bool(true),
                ])
            ),
            .retryingError(message: "temporary failure", willRetry: true)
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
