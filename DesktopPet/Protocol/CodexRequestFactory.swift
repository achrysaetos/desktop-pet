import Foundation

enum CodexRequestFactory {
    static let initializeParams: JSONValue = .object([
        "clientInfo": .object([
            "name": .string("macos_pet"),
            "title": .string("macOS Pet"),
            "version": .string("0.1.0"),
        ]),
        "capabilities": .object([
            "mcpServerOpenaiFormElicitation": .bool(true),
        ]),
    ])

    static func resumeThreadParams(threadID: String, cwd: String) -> JSONValue {
        .object([
            "threadId": .string(threadID),
            "cwd": .string(cwd),
        ])
    }

    static func startThreadParams(cwd: String) -> JSONValue {
        .object(["cwd": .string(cwd)])
    }

    static func startTurnParams(threadID: String, text: String) -> JSONValue {
        .object([
            "threadId": .string(threadID),
            "input": .array([
                .object([
                    "type": .string("text"),
                    "text": .string(text),
                ]),
            ]),
        ])
    }

    static func interruptParams(threadID: String, turnID: String) -> JSONValue {
        .object([
            "threadId": .string(threadID),
            "turnId": .string(turnID),
        ])
    }
}

enum RPCWireEncoder {
    static func request(id: RPCID, method: String, params: JSONValue) throws -> Data {
        try encode(WireRequest(id: id, method: method, params: params))
    }

    static func notification(method: String, params: JSONValue = .object([:])) throws -> Data {
        try encode(WireNotification(method: method, params: params))
    }

    static func response(id: RPCID, result: JSONValue) throws -> Data {
        try encode(WireResponse(id: id, result: result))
    }

    static func failure(id: RPCID, error: RPCError) throws -> Data {
        try encode(WireFailure(id: id, error: error))
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }
}

private struct WireRequest: Encodable {
    let id: RPCID
    let method: String
    let params: JSONValue
}

private struct WireNotification: Encodable {
    let method: String
    let params: JSONValue
}

private struct WireResponse: Encodable {
    let id: RPCID
    let result: JSONValue
}

private struct WireFailure: Encodable {
    let id: RPCID
    let error: RPCError
}
