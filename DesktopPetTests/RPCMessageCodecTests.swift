import XCTest
@testable import DesktopPet

final class RPCMessageCodecTests: XCTestCase {
    func testDecodesResponseWithUnknownFields() throws {
        let line = Data(#"{"id":4,"result":{"thread":{"id":"thr_1"}},"future":true}"#.utf8)

        let message = try RPCMessageCodec.decode(line)

        XCTAssertEqual(
            message,
            .response(
                id: .integer(4),
                result: .object(["thread": .object(["id": .string("thr_1")])])
            )
        )
    }

    func testDecodesServerRequestAndNotification() throws {
        let request = try RPCMessageCodec.decode(
            Data(#"{"id":"approval-1","method":"item/commandExecution/requestApproval","params":{"command":"ls"}}"#.utf8)
        )
        let notification = try RPCMessageCodec.decode(
            Data(#"{"method":"item/agentMessage/delta","params":{"delta":"Hi"}}"#.utf8)
        )

        XCTAssertEqual(
            request,
            .request(
                id: .string("approval-1"),
                method: "item/commandExecution/requestApproval",
                params: .object(["command": .string("ls")])
            )
        )
        XCTAssertEqual(
            notification,
            .notification(
                method: "item/agentMessage/delta",
                params: .object(["delta": .string("Hi")])
            )
        )
    }

    func testDecodesProtocolError() throws {
        let message = try RPCMessageCodec.decode(
            Data(#"{"id":7,"error":{"code":-32602,"message":"Invalid params"}}"#.utf8)
        )

        XCTAssertEqual(
            message,
            .failure(
                id: .integer(7),
                error: RPCError(code: -32602, message: "Invalid params", data: nil)
            )
        )
    }

    func testRejectsMalformedAndAmbiguousMessages() {
        XCTAssertThrowsError(try RPCMessageCodec.decode(Data("not-json".utf8)))
        XCTAssertThrowsError(try RPCMessageCodec.decode(Data(#"{"id":1}"#.utf8)))
    }
}
