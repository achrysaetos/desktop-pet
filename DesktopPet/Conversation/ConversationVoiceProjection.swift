import Foundation

enum ConversationVoiceComposerPresentation: Equatable, Sendable {
    case text(failureHint: String?)
    case voice(text: String, status: String?)

    var isVoiceActive: Bool {
        if case .voice = self { return true }
        return false
    }

    var displayText: String {
        switch self {
        case .text:
            ""
        case let .voice(text, status):
            text.isEmpty ? status ?? "" : text
        }
    }

    var failureHint: String? {
        guard case let .text(failureHint) = self else { return nil }
        return failureHint
    }
}

struct ConversationVoiceProjection {
    private static let failureHint =
        "Live Voice ended. Continue typing or retry."

    private(set) var composer:
        ConversationVoiceComposerPresentation = .text(failureHint: nil)

    private var sessionIsActive = false
    private var observedUserRevision: UInt64?
    private var observedAssistantRevision: UInt64?
    private var activeRole: RealtimeTranscriptRole?
    private var assistantMessage: ConversationDisplayMessage?

    mutating func discardTaskScopedAssistantReply() {
        activeRole = nil
        assistantMessage = nil
    }

    mutating func consume(
        _ presentation: LiveVoicePresentation,
        now: Date
    ) -> ConversationDisplayMessage? {
        switch presentation.state {
        case .unavailable, .idle:
            return leaveVoice(failureHint: nil, now: now)
        case .failed:
            return leaveVoice(failureHint: Self.failureHint, now: now)
        case .requestingPermission, .connecting, .listening, .speaking,
            .stopping:
            beginVoiceIfNeeded()
        }

        let userChanged = Self.changedRevision(
            presentation.userCaption?.revision,
            observed: &observedUserRevision
        )
        let assistantChanged = Self.changedRevision(
            presentation.assistantCaption?.revision,
            observed: &observedAssistantRevision
        )

        if userChanged, let caption = presentation.userCaption {
            activeRole = .user
            composer = .voice(text: caption.text, status: nil)
        }

        if assistantChanged, let caption = presentation.assistantCaption {
            return consumeAssistant(caption, now: now)
        }

        if userChanged {
            return nil
        }

        if presentation.assistantIsSpeaking {
            composer = .voice(text: "", status: nil)
            return nil
        }

        if
            case .stopping = presentation.state,
            presentation.userCaption == nil
        {
            composer = .voice(
                text: "",
                status: statusText(for: presentation.state)
            )
        } else if case let .voice(text, _) = composer, !text.isEmpty {
            composer = .voice(text: text, status: nil)
        } else {
            composer = .voice(
                text: "",
                status: statusText(for: presentation.state)
            )
        }
        return nil
    }

    private mutating func beginVoiceIfNeeded() {
        guard !sessionIsActive else { return }
        sessionIsActive = true
        observedUserRevision = nil
        observedAssistantRevision = nil
        activeRole = nil
        assistantMessage = nil
    }

    private mutating func leaveVoice(
        failureHint: String?,
        now: Date
    ) -> ConversationDisplayMessage? {
        var finalizedPartial: ConversationDisplayMessage?
        if
            var message = assistantMessage,
            message.finalizedAt == nil
        {
            message.finalizedAt = now
            finalizedPartial = message
        }
        sessionIsActive = false
        observedUserRevision = nil
        observedAssistantRevision = nil
        activeRole = nil
        assistantMessage = nil
        composer = .text(failureHint: failureHint)
        return finalizedPartial
    }

    private static func changedRevision(
        _ revision: UInt64?,
        observed: inout UInt64?
    ) -> Bool {
        defer { observed = revision }
        guard let revision else { return false }
        return revision != observed
    }

    private mutating func consumeAssistant(
        _ caption: LiveVoiceCaption,
        now: Date
    ) -> ConversationDisplayMessage? {
        guard !caption.text.isEmpty else { return nil }
        composer = .voice(text: "", status: nil)

        var message: ConversationDisplayMessage
        if
            activeRole == .assistant,
            let existing = assistantMessage,
            existing.finalizedAt == nil
        {
            message = existing
            message.text = caption.text
            message.finalizedAt = caption.isFinal ? now : nil
        } else {
            message = ConversationDisplayMessage(
                id: UUID(),
                text: caption.text,
                createdAt: now,
                finalizedAt: caption.isFinal ? now : nil,
                opacity: 1
            )
        }
        activeRole = .assistant
        assistantMessage = message
        return message
    }

    private func statusText(for state: LiveVoiceState) -> String? {
        switch state {
        case .requestingPermission:
            "Requesting microphone permission…"
        case .connecting:
            "Connecting Live Voice…"
        case let .listening(muted):
            muted ? "Microphone muted" : "Listening…"
        case .stopping:
            "Stopping Live Voice…"
        case .speaking, .unavailable, .idle, .failed:
            nil
        }
    }
}
