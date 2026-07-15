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
