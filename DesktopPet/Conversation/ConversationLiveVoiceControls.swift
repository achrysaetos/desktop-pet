import Foundation

enum ConversationLiveVoiceAction: Equatable, Sendable {
    case start
    case mute
    case unmute
    case end
}

struct ConversationLiveVoiceInputs: Equatable, Sendable {
    let presentation: LiveVoicePresentation
    let connectionIsReady: Bool
    let hasTask: Bool
    let isSwitchingThread: Bool
    let isSubmittingInput: Bool
    let isTurnActive: Bool
}

struct ConversationLiveVoiceControl: Equatable, Sendable {
    let action: ConversationLiveVoiceAction
    let label: String
    let systemImage: String
    let isEnabled: Bool
    let help: String
}

enum ConversationLiveVoiceFailureLayout {
    static let maximumViewportHeight: CGFloat = 96
}

struct ConversationLiveVoiceSurfaceContent: Equatable, Sendable {
    let label: String
    let controls: [ConversationLiveVoiceControl]
}

enum ConversationLiveVoiceSurfaceProjection {
    static func content(
        for inputs: ConversationLiveVoiceInputs
    ) -> ConversationLiveVoiceSurfaceContent {
        let label = switch inputs.presentation.state {
        case let .unavailable(reason): reason.message
        case .idle, .listening: "Live Voice"
        case .requestingPermission: "Requesting microphone permission…"
        case .connecting: "Connecting Live Voice…"
        case .stopping: "Stopping Live Voice…"
        case let .failed(failure): failure.message
        }
        return ConversationLiveVoiceSurfaceContent(
            label: label,
            controls: ConversationLiveVoiceControlPolicy.controls(for: inputs)
        )
    }
}

enum ConversationLiveVoiceControlPolicy {
    static func controls(
        for inputs: ConversationLiveVoiceInputs
    ) -> [ConversationLiveVoiceControl] {
        switch inputs.presentation.state {
        case let .unavailable(reason):
            return [startControl(enabled: false, help: reason.message)]
        case .idle:
            return [
                startControl(
                    enabled: isEligible(inputs),
                    help: eligibilityHelp(for: inputs)
                ),
            ]
        case .requestingPermission, .connecting:
            return [endControl(enabled: true)]
        case let .listening(muted):
            return [
                muted ? unmuteControl() : muteControl(),
                endControl(enabled: true),
            ]
        case .stopping:
            return [endControl(enabled: false)]
        case let .failed(failure):
            guard failure.retryGate == .allowed else { return [] }
            return [
                startControl(
                    enabled: isEligible(inputs),
                    help: eligibilityHelp(for: inputs)
                ),
            ]
        }
    }

    private static func isEligible(_ inputs: ConversationLiveVoiceInputs) -> Bool {
        inputs.connectionIsReady
            && inputs.hasTask
            && !inputs.isSwitchingThread
            && !inputs.isSubmittingInput
            && !inputs.isTurnActive
    }

    private static func eligibilityHelp(for inputs: ConversationLiveVoiceInputs) -> String {
        guard inputs.connectionIsReady else { return "Connect to Codex to use Live Voice." }
        guard inputs.hasTask else { return "Choose a task before starting Live Voice." }
        guard !inputs.isSwitchingThread else {
            return "Wait for the task switch to finish before starting Live Voice."
        }
        guard !inputs.isSubmittingInput else {
            return "Wait for Desktop Pet to finish preparing before starting Live Voice."
        }
        guard !inputs.isTurnActive else {
            return "Wait for the active task to finish before starting Live Voice."
        }
        return "Start a live voice conversation."
    }

    private static func startControl(enabled: Bool, help: String) -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(
            action: .start,
            label: "Start Voice",
            systemImage: "mic.fill",
            isEnabled: enabled,
            help: help
        )
    }

    private static func muteControl() -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(
            action: .mute,
            label: "Mute",
            systemImage: "mic.slash.fill",
            isEnabled: true,
            help: "Mute your microphone."
        )
    }

    private static func unmuteControl() -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(
            action: .unmute,
            label: "Unmute",
            systemImage: "mic.fill",
            isEnabled: true,
            help: "Unmute your microphone."
        )
    }

    private static func endControl(enabled: Bool) -> ConversationLiveVoiceControl {
        ConversationLiveVoiceControl(
            action: .end,
            label: "End Voice",
            systemImage: "stop.circle.fill",
            isEnabled: enabled,
            help: enabled ? "End the live voice conversation." : "Live Voice is stopping."
        )
    }
}
