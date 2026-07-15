import XCTest
@testable import DesktopPet

final class JSONRPCMessageTests: XCTestCase {
    func testLineFramerRetainsPartialLineAndEmitsCompleteMessages() throws {
        var framer = JSONLineFramer()

        XCTAssertEqual(try framer.append(Data("{\"id\":1".utf8)), [])
        XCTAssertEqual(
            try framer.append(Data("}\n\n{\"method\":\"ready\"}\npartial".utf8)),
            ["{\"id\":1}", "{\"method\":\"ready\"}"]
        )
        XCTAssertEqual(try framer.append(Data(" line\n".utf8)), ["partial line"])
    }

    func testClassifierDistinguishesResponseNotificationAndServerRequest() throws {
        let response = try IncomingRPCMessage.decode(line: "{\"id\":7,\"result\":{\"ok\":true},\"future\":1}")
        let notification = try IncomingRPCMessage.decode(line: "{\"method\":\"turn/started\",\"params\":{\"turn\":{\"id\":\"turn-1\"}}}")
        let request = try IncomingRPCMessage.decode(line: "{\"id\":\"approval-1\",\"method\":\"item/fileChange/requestApproval\",\"params\":{\"itemId\":\"item-1\"}}")

        XCTAssertEqual(response, .response(id: .integer(7), result: .object(["ok": .bool(true)]), error: nil))
        XCTAssertEqual(notification, .notification(method: "turn/started", params: .object(["turn": .object(["id": .string("turn-1")])])) )
        XCTAssertEqual(request, .request(id: .string("approval-1"), method: "item/fileChange/requestApproval", params: .object(["itemId": .string("item-1")])))
    }

    func testPendingRequestClassifiesKnownAndUnknownMethods() {
        let params: JSONValue = .object(["reason": .string("Needed")])

        XCTAssertEqual(PendingServerRequest(id: .integer(1), method: "item/commandExecution/requestApproval", params: params).kind, .commandApproval)
        XCTAssertEqual(PendingServerRequest(id: .integer(2), method: "item/fileChange/requestApproval", params: params).kind, .fileApproval)
        XCTAssertEqual(PendingServerRequest(id: .integer(3), method: "item/permissions/requestApproval", params: params).kind, .permissionApproval)
        XCTAssertEqual(PendingServerRequest(id: .integer(4), method: "item/tool/requestUserInput", params: params).kind, .userInput)
        XCTAssertEqual(PendingServerRequest(id: .integer(5), method: "mcpServer/elicitation/request", params: params).kind, .mcpElicitation)
        XCTAssertEqual(PendingServerRequest(id: .integer(6), method: "future/request", params: params).kind, .unsupported)
    }

    func testLineFramerRejectsOversizedPartialFrame() {
        var framer = JSONLineFramer(maxFrameBytes: 8)

        XCTAssertThrowsError(try framer.append(Data(repeating: 0x61, count: 9))) { error in
            XCTAssertEqual(error as? JSONLineFramerError, .frameTooLarge(limit: 8))
        }
    }

    func testLineFramerRejectsIncompleteFrameAtEOF() throws {
        var framer = JSONLineFramer()
        XCTAssertEqual(try framer.append(Data("{\"id\":".utf8)), [])

        XCTAssertThrowsError(try framer.finish()) { error in
            XCTAssertEqual(error as? JSONLineFramerError, .incompleteFrame(bytes: 6))
        }
    }
}
