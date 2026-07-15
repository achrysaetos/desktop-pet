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
    case turnStarted(threadID: String, turnID: String)
    case agentDelta(threadID: String, turnID: String, delta: String)
    case itemStarted(threadID: String, turnID: String, item: JSONValue)
    case itemCompleted(threadID: String, turnID: String, item: JSONValue)
    case turnCompleted(
        threadID: String,
        turnID: String,
        status: TurnStatus,
        message: String?
    )
    case retryingError(
        threadID: String,
        turnID: String,
        message: String,
        willRetry: Bool
    )
    case pendingRequest(PendingServerRequest)
    case requestResolved(RPCID?)
    case compatibilityError(String)
    case disconnected(String)
}

enum CodexEventMapper {
    static func map(method: String, params: JSONValue) -> CodexEvent? {
        switch method {
        case "turn/started":
            guard
                let threadID = params["threadId"]?.stringValue,
                let turnID = params["turn"]?["id"]?.stringValue
            else { return nil }
            return .turnStarted(threadID: threadID, turnID: turnID)

        case "item/agentMessage/delta":
            guard
                let threadID = params["threadId"]?.stringValue,
                let turnID = params["turnId"]?.stringValue,
                let delta = params["delta"]?.stringValue
            else { return nil }
            return .agentDelta(threadID: threadID, turnID: turnID, delta: delta)

        case "item/started":
            guard
                let threadID = params["threadId"]?.stringValue,
                let turnID = params["turnId"]?.stringValue,
                let item = params["item"]
            else { return nil }
            return .itemStarted(threadID: threadID, turnID: turnID, item: item)

        case "item/completed":
            guard
                let threadID = params["threadId"]?.stringValue,
                let turnID = params["turnId"]?.stringValue,
                let item = params["item"]
            else { return nil }
            return .itemCompleted(threadID: threadID, turnID: turnID, item: item)

        case "turn/completed":
            guard
                let threadID = params["threadId"]?.stringValue,
                let turn = params["turn"],
                let turnID = turn["id"]?.stringValue,
                let rawStatus = turn["status"]?.stringValue
            else { return nil }
            let message = turn["error"]?["message"]?.stringValue
                ?? params["error"]?["message"]?.stringValue
            return .turnCompleted(
                threadID: threadID,
                turnID: turnID,
                status: TurnStatus(rawStatus),
                message: message
            )

        case "error":
            guard
                let threadID = params["threadId"]?.stringValue,
                let turnID = params["turnId"]?.stringValue
            else { return nil }
            let message = params["error"]?["message"]?.stringValue
                ?? params["message"]?.stringValue
                ?? "Unknown Codex error"
            return .retryingError(
                threadID: threadID,
                turnID: turnID,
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
