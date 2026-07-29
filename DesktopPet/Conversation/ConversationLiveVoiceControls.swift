import Foundation

enum ConversationLiveVoiceAction: Equatable, Sendable {
    case start
    case retry
    case mute
    case unmute
    case end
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

enum ConversationLiveVoicePresentationFormatting {
    static func captionLabel(for caption: LiveVoiceCaption) -> String {
        caption.role == .user ? "You" : "Desktop Pet"
    }

    static func visibleCaptionText(for caption: LiveVoiceCaption) -> String {
        caption.wasTruncated ? "\(caption.text) (truncated)" : caption.text
    }

    static func captionAccessibilityValue(
        for caption: LiveVoiceCaption
    ) -> String {
        caption.wasTruncated ? "\(caption.text), truncated" : caption.text
    }

    static func failureMessage(
        in presentation: LiveVoicePresentation
    ) -> String? {
        guard case let .failed(failure) = presentation.state else {
            return nil
        }
        return failure.message
    }
}

enum ConversationLiveVoiceControlPolicy {
    static func microphone(
        presentation: LiveVoicePresentation,
        eligibility: VoiceStartEligibility
    ) -> ConversationLiveVoiceControl {
        switch presentation.state {
        case .unavailable:
            return startControl(for: eligibility)
        case .idle:
            return startControl(for: eligibility)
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
            return retryControl(for: eligibility)
        }
    }

    static func activeControls(
        presentation: LiveVoicePresentation,
        eligibility: VoiceStartEligibility
    ) -> [ConversationLiveVoiceControl] {
        switch presentation.state {
        case .requestingPermission, .connecting:
            return [endControl(enabled: true)]
        case let .listening(muted), let .speaking(muted):
            return [muted ? unmuteControl() : muteControl(), endControl(enabled: true)]
        case .stopping:
            return [endControl(enabled: false)]
        case let .failed(failure):
            guard failure.retryGate == .allowed else { return [] }
            return [retryControl(for: eligibility)]
        case .unavailable, .idle:
            return []
        }
    }

    private static func startControl(
        for eligibility: VoiceStartEligibility
    ) -> ConversationLiveVoiceControl {
        let result = eligibilityResult(
            eligibility,
            eligibleHelp: "Start a live voice conversation."
        )
        return startControl(enabled: result.isEnabled, help: result.help)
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
        for eligibility: VoiceStartEligibility
    ) -> ConversationLiveVoiceControl {
        let result = eligibilityResult(
            eligibility,
            eligibleHelp: "Retry the live voice connection."
        )
        return ConversationLiveVoiceControl(
            action: .retry,
            label: "Retry Voice",
            systemImage: "arrow.clockwise",
            isEnabled: result.isEnabled,
            help: result.help
        )
    }

    private static func eligibilityResult(
        _ eligibility: VoiceStartEligibility,
        eligibleHelp: String
    ) -> (isEnabled: Bool, help: String) {
        switch eligibility {
        case .eligible:
            (true, eligibleHelp)
        case let .unavailable(reason):
            (false, reason.message)
        case let .blocked(message):
            (false, message)
        }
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
