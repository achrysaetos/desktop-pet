import Foundation

struct ConnectionInfo: Equatable, Sendable {
    let codexVersion: String
    let codexHome: String?
    let userAgent: String?
    let warning: String?
}

struct ThreadInfo: Equatable, Sendable {
    let id: String
    let cwd: String
    let model: String?
    let sandbox: String?
    let approvalPolicy: String?
    let approvalsReviewer: String?

    init(
        id: String,
        cwd: String,
        model: String?,
        sandbox: String?,
        approvalPolicy: String?,
        approvalsReviewer: String? = nil
    ) {
        self.id = id
        self.cwd = cwd
        self.model = model
        self.sandbox = sandbox
        self.approvalPolicy = approvalPolicy
        self.approvalsReviewer = approvalsReviewer
    }
}

struct TurnInfo: Equatable, Sendable {
    let id: String
}

enum TurnStatus: Equatable, Sendable {
    case completed
    case interrupted
    case failed
    case unknown(String)

    init(_ rawValue: String) {
        switch rawValue {
        case "completed": self = .completed
        case "interrupted": self = .interrupted
        case "failed": self = .failed
        default: self = .unknown(rawValue)
        }
    }
}

enum CodexEvent: Equatable, Sendable {
    case connected(ConnectionInfo)
    case threadReady(ThreadInfo)
    case turnStarted(String)
    case agentDelta(String)
    case itemStarted(JSONValue)
    case itemCompleted(JSONValue)
    case turnCompleted(id: String, status: TurnStatus, message: String?)
    case retryingError(message: String, willRetry: Bool)
    case pendingRequest(PendingServerRequest)
    case requestResolved(RPCID)
    case compatibilityError(String)
    case disconnected(String)
}

enum CodexEventMappingError: Error, Equatable, LocalizedError, Sendable {
    case invalidNotification(method: String, detail: String)

    var errorDescription: String? {
        switch self {
        case let .invalidNotification(method, detail):
            "Notification '\(method)' has invalid parameters: \(detail)."
        }
    }
}

enum CodexEventMapper {
    static func map(method: String, params: JSONValue) throws -> CodexEvent? {
        switch method {
        case "turn/started":
            try requireString("threadId", in: params, method: method)
            guard let id = params["turn"]?.objectValue?["id"]?.stringValue else {
                throw invalid(method, "turn.id must be a string")
            }
            return .turnStarted(id)

        case "item/agentMessage/delta":
            for key in ["threadId", "turnId", "itemId"] {
                try requireString(key, in: params, method: method)
            }
            guard let delta = params["delta"]?.stringValue else {
                throw invalid(method, "delta must be a string")
            }
            return .agentDelta(delta)

        case "item/started":
            for key in ["threadId", "turnId"] {
                try requireString(key, in: params, method: method)
            }
            guard params["startedAtMs"]?.int64Value != nil else {
                throw invalid(method, "startedAtMs must be an exact 64-bit integer")
            }
            guard let item = params["item"], item.objectValue != nil else {
                throw invalid(method, "item must be an object")
            }
            return .itemStarted(item)

        case "item/completed":
            for key in ["threadId", "turnId"] {
                try requireString(key, in: params, method: method)
            }
            guard params["completedAtMs"]?.int64Value != nil else {
                throw invalid(method, "completedAtMs must be an exact 64-bit integer")
            }
            guard let item = params["item"], item.objectValue != nil else {
                throw invalid(method, "item must be an object")
            }
            return .itemCompleted(item)

        case "turn/completed":
            try requireString("threadId", in: params, method: method)
            guard
                let turn = params["turn"], turn.objectValue != nil,
                let id = turn["id"]?.stringValue,
                let rawStatus = turn["status"]?.stringValue
            else { throw invalid(method, "turn.id and turn.status must be strings") }
            let message = turn["error"]?["message"]?.stringValue
            return .turnCompleted(
                id: id,
                status: TurnStatus(rawStatus),
                message: message
            )

        case "error":
            for key in ["threadId", "turnId"] {
                try requireString(key, in: params, method: method)
            }
            guard
                let message = params["error"]?.objectValue?["message"]?.stringValue,
                let willRetry = params["willRetry"]?.boolValue
            else {
                throw invalid(method, "error.message and willRetry are required")
            }
            return .retryingError(
                message: message,
                willRetry: willRetry
            )

        case "serverRequest/resolved":
            try requireString("threadId", in: params, method: method)
            guard let id = params["requestId"]?.rpcIDValue else {
                throw invalid(method, "requestId must be a string or exact 64-bit integer")
            }
            return .requestResolved(id)

        default:
            return nil
        }
    }

    private static func requireString(
        _ key: String,
        in params: JSONValue,
        method: String
    ) throws {
        guard params.objectValue != nil, params[key]?.stringValue != nil else {
            throw invalid(method, "\(key) must be a string")
        }
    }

    private static func invalid(_ method: String, _ detail: String) -> CodexEventMappingError {
        .invalidNotification(method: method, detail: detail)
    }
}

extension JSONValue {
    var rpcIDValue: RPCID? {
        switch self {
        case let .string(value): .string(value)
        case let .number(value): Int64(exactly: value).map(RPCID.integer)
        default: nil
        }
    }
}
