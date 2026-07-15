import Foundation

struct RPCError: Error, Codable, Equatable, Sendable, LocalizedError {
    let code: Int
    let message: String
    let data: JSONValue?

    var errorDescription: String? { message }
}

enum IncomingRPCMessage: Equatable, Sendable {
    case response(id: RPCID, result: JSONValue, error: RPCError?)
    case request(id: RPCID, method: String, params: JSONValue)
    case notification(method: String, params: JSONValue)

    static func decode(line: String) throws -> IncomingRPCMessage {
        try decode(data: Data(line.utf8))
    }

    static func decode(data: Data) throws -> IncomingRPCMessage {
        let envelope = try JSONDecoder().decode(RPCEnvelope.self, from: data)

        if let id = envelope.id, let method = envelope.method {
            guard envelope.result == nil, envelope.error == nil else {
                throw RPCMessageDecodingError.ambiguousEnvelope
            }
            return .request(id: id, method: method, params: envelope.params ?? .object([:]))
        }

        if let method = envelope.method, envelope.id == nil {
            guard envelope.result == nil, envelope.error == nil else {
                throw RPCMessageDecodingError.ambiguousEnvelope
            }
            return .notification(method: method, params: envelope.params ?? .object([:]))
        }

        if let id = envelope.id, envelope.method == nil,
           envelope.result != nil || envelope.error != nil {
            return .response(
                id: id,
                result: envelope.result ?? .null,
                error: envelope.error
            )
        }

        throw RPCMessageDecodingError.unrecognizedEnvelope
    }
}

enum RPCMessage: Equatable, Sendable {
    case response(id: RPCID, result: JSONValue)
    case failure(id: RPCID, error: RPCError)
    case request(id: RPCID, method: String, params: JSONValue)
    case notification(method: String, params: JSONValue)
}

enum RPCMessageCodec {
    static func decode(_ data: Data) throws -> RPCMessage {
        switch try IncomingRPCMessage.decode(data: data) {
        case let .response(id, result, error):
            if let error {
                return .failure(id: id, error: error)
            }
            return .response(id: id, result: result)
        case let .request(id, method, params):
            return .request(id: id, method: method, params: params)
        case let .notification(method, params):
            return .notification(method: method, params: params)
        }
    }
}

enum RPCMessageDecodingError: Error, Equatable {
    case ambiguousEnvelope
    case unrecognizedEnvelope
}

private struct RPCEnvelope: Decodable {
    let id: RPCID?
    let method: String?
    let params: JSONValue?
    let result: JSONValue?
    let error: RPCError?
}

enum JSONLineFramerError: Error, Equatable, Sendable {
    case frameTooLarge(limit: Int)
    case incompleteFrame(bytes: Int)
}

struct JSONLineFramer: Sendable {
    let maxFrameBytes: Int
    private var buffer = Data()

    init(maxFrameBytes: Int = 8 * 1024 * 1024) {
        self.maxFrameBytes = max(1, maxFrameBytes)
    }

    mutating func append(_ data: Data) throws -> [String] {
        buffer.append(data)
        var lines: [String] = []

        while let newline = buffer.firstIndex(of: 0x0A) {
            let lineData = buffer[..<newline]
            guard lineData.count <= maxFrameBytes else {
                buffer.removeAll(keepingCapacity: false)
                throw JSONLineFramerError.frameTooLarge(limit: maxFrameBytes)
            }
            buffer.removeSubrange(...newline)
            guard let line = String(data: lineData, encoding: .utf8) else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                lines.append(trimmed)
            }
        }

        guard buffer.count <= maxFrameBytes else {
            buffer.removeAll(keepingCapacity: false)
            throw JSONLineFramerError.frameTooLarge(limit: maxFrameBytes)
        }

        return lines
    }

    mutating func finish() throws {
        guard !buffer.isEmpty else { return }
        let byteCount = buffer.count
        buffer.removeAll(keepingCapacity: false)
        throw JSONLineFramerError.incompleteFrame(bytes: byteCount)
    }
}

struct PendingServerRequest: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case commandApproval
        case fileApproval
        case permissionApproval
        case userInput
        case mcpElicitation
        case unsupported
    }

    let id: RPCID
    let method: String
    let params: JSONValue

    var kind: Kind {
        switch method {
        case "item/commandExecution/requestApproval": .commandApproval
        case "item/fileChange/requestApproval": .fileApproval
        case "item/permissions/requestApproval": .permissionApproval
        case "item/tool/requestUserInput": .userInput
        case "mcpServer/elicitation/request": .mcpElicitation
        default: .unsupported
        }
    }
}
