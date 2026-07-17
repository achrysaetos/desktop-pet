import Foundation

struct ToolActivityIdentity: Hashable, Sendable {
    let turnID: String
    let itemID: String
}

enum CharacterToolActivityKind: Equatable, Sendable {
    case command
    case fileChange
    case webSearch
    case integration
    case other
}

struct CharacterToolActivitySummary: Identifiable, Equatable, Sendable {
    let id: ToolActivityIdentity
    let kind: CharacterToolActivityKind
    let isComplete: Bool
}

struct CharacterRequestSummary: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case approval
        case input
        case unsupported
    }

    let id: RPCID
    let kind: Kind
    let isResponding: Bool

    var isActionable: Bool {
        !isResponding && kind != .unsupported
    }
}

struct CharacterSourceSnapshot: Equatable, Sendable {
    let selectionGeneration: Int
    let connectionState: PetConnectionState
    let healthState: PetHealthState
    let threadID: String?
    let activeTurnID: String?
    let petOwnedTurnID: String?
    let isTurnActive: Bool
    let responseText: String
    let tools: [CharacterToolActivitySummary]
    let requests: [CharacterRequestSummary]
    let terminalTurnID: String?
    let turnStatus: TurnStatus?
    let visibleError: String?

    var oldestActionableRequest: CharacterRequestSummary? {
        requests.first(where: { $0.isActionable && $0.kind == .approval })
            ?? requests.first(where: { $0.isActionable })
    }

    static func diff(
        from previous: CharacterSourceSnapshot,
        to current: CharacterSourceSnapshot
    ) -> CharacterSnapshotDiff {
        let selectionChanged = previous.selectionGeneration != current.selectionGeneration
        let errorChanged = previous.visibleError != current.visibleError

        guard !selectionChanged else {
            return CharacterSnapshotDiff(
                selectionChanged: true,
                responseAppend: nil,
                responseReset: false,
                startedTools: [],
                completedTools: [],
                appearedRequests: [],
                resolvedRequestIDs: [],
                terminalReaction: nil,
                errorChanged: false
            )
        }

        let responseChange = responseChange(from: previous.responseText, to: current.responseText)
        let previousTools = summariesByID(previous.tools)
        let startedTools = current.tools.filter { tool in
            previousTools[tool.id] == nil && !tool.isComplete
        }
        let completedTools = current.tools.filter { tool in
            tool.isComplete && previousTools[tool.id]?.isComplete != true
        }

        let previousRequestIDs = Set(previous.requests.map(\.id))
        let currentRequestIDs = Set(current.requests.map(\.id))
        let appearedRequests = current.requests.filter {
            $0.isActionable && !previousRequestIDs.contains($0.id)
        }
        let resolvedRequestIDs = previous.requests
            .map(\.id)
            .filter { !currentRequestIDs.contains($0) }

        return CharacterSnapshotDiff(
            selectionChanged: false,
            responseAppend: responseChange.append,
            responseReset: responseChange.reset,
            startedTools: startedTools,
            completedTools: completedTools,
            appearedRequests: appearedRequests,
            resolvedRequestIDs: resolvedRequestIDs,
            terminalReaction: terminalReaction(from: previous, to: current),
            errorChanged: errorChanged
        )
    }

    private static func responseChange(
        from previous: String,
        to current: String
    ) -> (append: String?, reset: Bool) {
        guard previous != current else {
            return (nil, false)
        }
        guard current.hasPrefix(previous) else {
            return (nil, true)
        }

        let suffix = String(current.dropFirst(previous.count))
        return (suffix.isEmpty ? nil : suffix, false)
    }

    private static func summariesByID(
        _ tools: [CharacterToolActivitySummary]
    ) -> [ToolActivityIdentity: CharacterToolActivitySummary] {
        tools.reduce(into: [:]) { summaries, tool in
            summaries[tool.id] = tool
        }
    }

    private static func terminalReaction(
        from previous: CharacterSourceSnapshot,
        to current: CharacterSourceSnapshot
    ) -> CharacterReaction? {
        guard
            let terminalTurnID = current.terminalTurnID,
            terminalTurnID != previous.terminalTurnID
                || current.turnStatus != previous.turnStatus
        else {
            return nil
        }

        switch current.turnStatus {
        case .completed:
            return .success
        case .interrupted:
            return .interruption
        case .failed, .unknown, nil:
            return nil
        }
    }
}

struct CharacterSnapshotDiff: Equatable, Sendable {
    let selectionChanged: Bool
    let responseAppend: String?
    let responseReset: Bool
    let startedTools: [CharacterToolActivitySummary]
    let completedTools: [CharacterToolActivitySummary]
    let appearedRequests: [CharacterRequestSummary]
    let resolvedRequestIDs: [RPCID]
    let terminalReaction: CharacterReaction?
    let errorChanged: Bool
}

@MainActor
extension PetSession {
    var characterSourceSnapshot: CharacterSourceSnapshot {
        CharacterSourceSnapshot(
            selectionGeneration: selectionGeneration,
            connectionState: connectionState,
            healthState: healthState,
            threadID: threadInfo?.id,
            activeTurnID: activeTurnID,
            petOwnedTurnID: petOwnedTurnID,
            isTurnActive: isTurnActive,
            responseText: responseText,
            tools: toolActivity.map {
                CharacterToolActivitySummary(
                    id: $0.id,
                    kind: $0.kind,
                    isComplete: $0.isComplete
                )
            },
            requests: pendingRequests.map { request in
                CharacterRequestSummary(
                    id: request.id,
                    kind: request.isApproval
                        ? .approval
                        : (request.isInput ? .input : .unsupported),
                    isResponding: respondingRequestIDs.contains(request.id)
                )
            },
            terminalTurnID: terminalTurnID,
            turnStatus: turnStatus,
            visibleError: operationalError ?? lastError
        )
    }
}
