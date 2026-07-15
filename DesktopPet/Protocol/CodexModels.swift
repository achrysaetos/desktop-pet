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
    case requestResolved(RPCID?)
    case compatibilityError(String)
    case disconnected(String)
}

enum CodexEventMapper {
    static func map(method: String, params: JSONValue) -> CodexEvent? {
        switch method {
        case "turn/started":
            guard let id = params["turn"]?["id"]?.stringValue else { return nil }
            return .turnStarted(id)

        case "item/agentMessage/delta":
            guard let delta = params["delta"]?.stringValue else { return nil }
            return .agentDelta(delta)

        case "item/started":
            return params["item"].map(CodexEvent.itemStarted)

        case "item/completed":
            return params["item"].map(CodexEvent.itemCompleted)

        case "turn/completed":
            guard
                let turn = params["turn"],
                let id = turn["id"]?.stringValue,
                let rawStatus = turn["status"]?.stringValue
            else { return nil }
            let message = turn["error"]?["message"]?.stringValue
                ?? params["error"]?["message"]?.stringValue
            return .turnCompleted(
                id: id,
                status: TurnStatus(rawStatus),
                message: message
            )

        case "error":
            let message = params["error"]?["message"]?.stringValue
                ?? params["message"]?.stringValue
                ?? "Unknown Codex error"
            return .retryingError(
                message: message,
                willRetry: params["willRetry"]?.boolValue ?? false
            )

        case "serverRequest/resolved":
            return .requestResolved(params["requestId"]?.rpcIDValue)

        default:
            return nil
        }
    }
}

extension JSONValue {
    var rpcIDValue: RPCID? {
        switch self {
        case let .string(value): .string(value)
        case let .number(value) where value.rounded() == value: .integer(Int64(value))
        default: nil
        }
    }
}
