import Foundation

enum ConversationLiveVoiceAction: Equatable, Sendable {
    case start
    case retry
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

enum ConversationLiveVoiceCaptionLayout {
    static let maximumViewportHeight: CGFloat = 160
}

enum ConversationLiveVoiceFailureLayout {
    static let maximumViewportHeight: CGFloat = 96
}

struct ConversationLiveVoiceCaptionRow: Equatable, Sendable {
    let label: String
    let text: String
    let isTruncated: Bool
}

struct ConversationLiveVoiceSurfaceContent: Equatable, Sendable {
    let captions: [ConversationLiveVoiceCaptionRow]
    let failureMessage: String?
    let controls: [ConversationLiveVoiceControl]
    let showsComposerMicrophone: Bool
}

enum ConversationLiveVoiceSurfaceProjection {
    static func content(
        for inputs: ConversationLiveVoiceInputs
    ) -> ConversationLiveVoiceSurfaceContent {
        let presentation = inputs.presentation
        var captions: [ConversationLiveVoiceCaptionRow] = []
        for caption in [presentation.userCaption, presentation.assistantCaption] {
            guard let caption else { continue }
            captions.append(
                ConversationLiveVoiceCaptionRow(
                    label: caption.role == .user ? "You" : "Desktop Pet",
                    text: caption.text,
                    isTruncated: caption.wasTruncated
                )
            )
        }
        let failureMessage: String?
        if case let .failed(failure) = presentation.state {
            failureMessage = failure.message
        } else {
            failureMessage = nil
        }
        let controls = ConversationLiveVoiceControlPolicy.activeControls(for: inputs)
        return ConversationLiveVoiceSurfaceContent(
            captions: captions,
            failureMessage: failureMessage,
            controls: controls,
            showsComposerMicrophone: !controls.contains { $0.action == .retry }
        )
    }
}

enum ConversationLiveVoiceControlPolicy {
    static func microphone(
        for inputs: ConversationLiveVoiceInputs
    ) -> ConversationLiveVoiceControl {
        switch inputs.presentation.state {
        case let .unavailable(reason):
            return startControl(enabled: false, help: reason.message)
        case .idle:
            return startControl(enabled: isEligible(inputs), help: eligibilityHelp(for: inputs))
        case .requestingPermission, .connecting:
            return endControl(enabled: true)
        case let .listening(muted), let .speaking(muted):
            return muted ? unmuteControl() : muteControl()
        case .stopping:
            return ConversationLiveVoiceControl(
                action: .end,
                label: "Stopping",
                systemImage: "stop.circle.fill",
                isEnabled: false,
                help: "Live Voice is stopping."
            )
        case let .failed(failure):
            guard failure.retryGate == .allowed else {
                return startControl(
                    enabled: false,
                    help: "Reconnect to Codex before starting Live Voice again."
                )
            }
            return retryControl(for: inputs)
        }
    }

    static func activeControls(
        for inputs: ConversationLiveVoiceInputs
    ) -> [ConversationLiveVoiceControl] {
        switch inputs.presentation.state {
        case .requestingPermission, .connecting:
            return [endControl(enabled: true)]
        case let .listening(muted), let .speaking(muted):
            return [muted ? unmuteControl() : muteControl(), endControl(enabled: true)]
        case .stopping:
            return [endControl(enabled: false)]
        case let .failed(failure):
            guard failure.retryGate == .allowed else { return [] }
            return [retryControl(for: inputs)]
        case .unavailable, .idle:
            return []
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

    private static func retryControl(
        for inputs: ConversationLiveVoiceInputs
    ) -> ConversationLiveVoiceControl {
        let isEnabled = isEligible(inputs)
        return ConversationLiveVoiceControl(
            action: .retry,
            label: "Retry Voice",
            systemImage: "arrow.clockwise",
            isEnabled: isEnabled,
            help: isEnabled
                ? "Retry the live voice connection."
                : eligibilityHelp(for: inputs)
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
