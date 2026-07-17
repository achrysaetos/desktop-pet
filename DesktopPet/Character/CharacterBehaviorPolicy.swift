import Foundation

enum CharacterReactionDirective: Equatable, Sendable {
    case none
    case interrupt
    case replace(CharacterReaction)
}

struct CharacterBehaviorDecision: Equatable, Sendable {
    let intent: CharacterIntent
    let targetRequestID: RPCID?
    let reaction: CharacterReactionDirective
}

enum CharacterBehaviorPolicy {
    static func evaluate(
        snapshot: CharacterSourceSnapshot,
        diff: CharacterSnapshotDiff? = nil,
        rendererFailed: Bool = false
    ) -> CharacterBehaviorDecision {
        let target = snapshot.oldestActionableRequest
        let presentation = presentation(
            snapshot: snapshot,
            responseAppended: diff?.responseAppend?.isEmpty == false,
            rendererFailed: rendererFailed,
            target: target
        )

        return CharacterBehaviorDecision(
            intent: presentation.intent,
            targetRequestID: presentation.targetRequestID,
            reaction: reaction(
                for: presentation.intent.base,
                diff: diff
            )
        )
    }

    private static func presentation(
        snapshot: CharacterSourceSnapshot,
        responseAppended: Bool,
        rendererFailed: Bool,
        target: CharacterRequestSummary?
    ) -> (intent: CharacterIntent, targetRequestID: RPCID?) {
        if rendererFailed || snapshot.visibleError != nil || snapshot.healthState.isError {
            return (intent(.error, .concerned, attention: .speechBubble), nil)
        }

        if let target, target.kind == .approval {
            return (
                intent(.waitingForApproval, .concerned, attention: .speechBubble),
                target.id
            )
        }
        if let target, target.kind == .input {
            return (
                intent(.waitingForInput, .curious, attention: .speechBubble),
                target.id
            )
        }
        if snapshot.healthState == .needsFolder {
            return (intent(.waitingForInput, .curious, attention: .speechBubble), nil)
        }
        if snapshot.healthState == .offline
            || snapshot.connectionState == .disconnected
        {
            return (intent(.offline, .neutral, attention: .none), nil)
        }
        if snapshot.healthState == .connecting
            || snapshot.healthState == .unknown
            || snapshot.connectionState == .connecting
        {
            return (intent(.connecting, .curious, attention: .controlsPanel), nil)
        }
        if snapshot.isTurnActive && responseAppended {
            return (
                intent(
                    .speaking,
                    .pleased,
                    speaking: true,
                    attention: .speechBubble
                ),
                nil
            )
        }
        if snapshot.isTurnActive || snapshot.healthState == .working {
            return (intent(.working, .focused, attention: .controlsPanel), nil)
        }
        return (intent(.ready, .neutral, attention: .cursor), nil)
    }

    private static func intent(
        _ base: CharacterBaseState,
        _ mood: CharacterMood,
        speaking: Bool = false,
        attention: CharacterAttentionMode
    ) -> CharacterIntent {
        CharacterIntent(
            base: base,
            mood: mood,
            speaking: speaking,
            attention: attention
        )
    }

    private static func reaction(
        for base: CharacterBaseState,
        diff: CharacterSnapshotDiff?
    ) -> CharacterReactionDirective {
        if base == .error || base == .waitingForApproval || base == .waitingForInput {
            return .interrupt
        }
        guard let diff else { return .none }
        if diff.selectionChanged { return .interrupt }
        if let terminalReaction = diff.terminalReaction {
            return .replace(terminalReaction)
        }
        if !diff.startedTools.isEmpty {
            return .replace(.acknowledge)
        }
        return .none
    }
}

private extension PetHealthState {
    var isError: Bool {
        if case .error = self { return true }
        return false
    }
}
