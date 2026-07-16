import XCTest
@testable import DesktopPet

final class CodexRequestFactoryTests: XCTestCase {
    func testInitializeAdvertisesOnlyClientInfoAndFormElicitation() {
        let params = CodexRequestFactory.initializeParams

        XCTAssertEqual(params["clientInfo"]?["name"], .string("macos_pet"))
        XCTAssertEqual(params["clientInfo"]?["title"], .string("macOS Pet"))
        XCTAssertEqual(params["clientInfo"]?["version"], .string("0.1.0"))
        XCTAssertEqual(
            params["capabilities"]?["mcpServerOpenaiFormElicitation"],
            .bool(true)
        )
        XCTAssertNil(params["capabilities"]?["experimentalApi"])
        XCTAssertNil(params["capabilities"]?["optOutNotificationMethods"])
        XCTAssertNil(params["attestation"])
        XCTAssertEqual(params.objectValue?.count, 2)
    }

    func testThreadRequestsContainNoConfigurationOverrides() {
        XCTAssertEqual(
            CodexRequestFactory.resumeThreadParams(
                threadID: "thread-1",
                cwd: "/tmp/project"
            ),
            .object([
                "threadId": .string("thread-1"),
                "cwd": .string("/tmp/project"),
            ])
        )
        XCTAssertEqual(
            CodexRequestFactory.startThreadParams(cwd: "/tmp/project"),
            .object(["cwd": .string("/tmp/project")])
        )
    }

    func testRecentThreadRequestUsesExactWorkspaceAndAllInteractiveSources() {
        XCTAssertEqual(
            CodexRequestFactory.listThreadsParams(cwd: "/tmp/project", limit: 10),
            .object([
                "cwd": .string("/tmp/project"),
                "archived": .bool(false),
                "limit": .number(10),
                "sortKey": .string("recency_at"),
                "sortDirection": .string("desc"),
                "sourceKinds": .array([
                    .string("cli"),
                    .string("vscode"),
                    .string("appServer"),
                ]),
            ])
        )
    }

    func testModelPaginationAndThreadUnsubscribeParametersAreMinimal() {
        XCTAssertEqual(
            CodexRequestFactory.listModelsParams(cursor: nil),
            .object(["includeHidden": .bool(false)])
        )
        XCTAssertEqual(
            CodexRequestFactory.listModelsParams(cursor: "page-2"),
            .object([
                "includeHidden": .bool(false),
                "cursor": .string("page-2"),
            ])
        )
        XCTAssertEqual(
            CodexRequestFactory.unsubscribeThreadParams(threadID: "thread-1"),
            .object(["threadId": .string("thread-1")])
        )
    }

    func testTurnRequestContainsOnlyThreadAndTextInput() {
        XCTAssertEqual(
            CodexRequestFactory.startTurnParams(
                threadID: "thread-1",
                text: "Hello, Codex"
            ),
            .object([
                "threadId": .string("thread-1"),
                "input": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string("Hello, Codex"),
                    ]),
                ]),
            ])
        )
    }

    func testTurnRequestAddsOnlyExplicitOverrides() {
        XCTAssertEqual(
            CodexRequestFactory.startTurnParams(
                threadID: "thread-1",
                text: "Hello",
                overrides: .init(model: "gpt-5.2-codex", approvalsReviewer: .autoReview)
            ),
            .object([
                "threadId": .string("thread-1"),
                "input": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string("Hello"),
                    ]),
                ]),
                "model": .string("gpt-5.2-codex"),
                "approvalsReviewer": .string("auto_review"),
            ])
        )
        XCTAssertNil(
            CodexRequestFactory.startTurnParams(
                threadID: "thread-1",
                text: "Hello",
                overrides: .inherited
            )["model"]
        )
    }

    func testSteerRequestCarriesExpectedTurnIdentity() {
        XCTAssertEqual(
            CodexRequestFactory.steerTurnParams(
                threadID: "thread-1",
                expectedTurnID: "turn-1",
                text: "Focus on the parser"
            ),
            .object([
                "threadId": .string("thread-1"),
                "expectedTurnId": .string("turn-1"),
                "input": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string("Focus on the parser"),
                    ]),
                ]),
            ])
        )
    }

    func testWireEncoderWritesOneCompactJSONLine() throws {
        let data = try RPCWireEncoder.request(
            id: .string("request-1"),
            method: "thread/start",
            params: .object(["cwd": .string("/tmp/project")])
        )
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))

        XCTAssertTrue(text.hasSuffix("\n"))
        XCTAssertEqual(text.filter { $0 == "\n" }.count, 1)
        let decoded = try IncomingRPCMessage.decode(data: Data(text.dropLast().utf8))
        XCTAssertEqual(
            decoded,
            .request(
                id: .string("request-1"),
                method: "thread/start",
                params: .object(["cwd": .string("/tmp/project")])
            )
        )
    }
}
