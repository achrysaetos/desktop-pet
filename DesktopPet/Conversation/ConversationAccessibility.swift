import AppKit

@MainActor
protocol ConversationAccessibilityAnnouncing: AnyObject {
    func announce(_ message: String)
    func announceVoice(_ caption: LiveVoiceCaptionAnnouncement)
}

extension ConversationAccessibilityAnnouncing {
    func announceVoice(_ caption: LiveVoiceCaptionAnnouncement) {
        announce(SystemConversationAccessibilityAnnouncementText.notification(for: caption))
    }
}

struct ConversationAccessibilityAnnouncementTracker {
    private var announcedMessageIDs: Set<UUID> = []

    mutating func newAnnouncements(
        in messages: [ConversationDisplayMessage]
    ) -> [String] {
        messages.compactMap { message in
            guard
                message.finalizedAt != nil,
                announcedMessageIDs.insert(message.id).inserted
            else { return nil }
            return message.text
        }
    }
}

struct LiveVoiceCaptionAnnouncement: Equatable, Sendable {
    let role: RealtimeTranscriptRole
    let text: String
}

struct LiveVoiceCaptionAnnouncementTracker {
    private var announcedUserRevision: UInt64?
    private var announcedAssistantRevision: UInt64?

    mutating func newAnnouncements(
        in presentation: LiveVoicePresentation
    ) -> [LiveVoiceCaptionAnnouncement] {
        var announcements: [LiveVoiceCaptionAnnouncement] = []
        for caption in [presentation.userCaption, presentation.assistantCaption] {
            guard
                let caption,
                caption.isFinal,
                announcedRevision(for: caption.role) != caption.revision
            else { continue }
            setAnnouncedRevision(caption.revision, for: caption.role)
            announcements.append(
                LiveVoiceCaptionAnnouncement(role: caption.role, text: caption.text)
            )
        }
        return announcements
    }

    private func announcedRevision(for role: RealtimeTranscriptRole) -> UInt64? {
        switch role {
        case .user: announcedUserRevision
        case .assistant: announcedAssistantRevision
        }
    }

    private mutating func setAnnouncedRevision(
        _ revision: UInt64,
        for role: RealtimeTranscriptRole
    ) {
        switch role {
        case .user: announcedUserRevision = revision
        case .assistant: announcedAssistantRevision = revision
        }
    }
}

enum SystemConversationAccessibilityAnnouncementText {
    private static let maximumReplyUTF8Bytes = 512
    private static let longReplyAnnouncement = "Desktop Pet completed a long reply."

    static func notification(for reply: String) -> String {
        let utf8 = reply.utf8
        if let limit = utf8.index(
            utf8.startIndex,
            offsetBy: Self.maximumReplyUTF8Bytes,
            limitedBy: utf8.endIndex
        ), limit != utf8.endIndex {
            return Self.longReplyAnnouncement
        }
        return "Desktop Pet says: \(reply)"
    }

    static func notification(
        for voiceCaption: LiveVoiceCaptionAnnouncement
    ) -> String {
        let prefix = switch voiceCaption.role {
        case .user: "You said: "
        case .assistant: "Desktop Pet said: "
        }
        let utf8 = voiceCaption.text.utf8
        if let limit = utf8.index(
            utf8.startIndex,
            offsetBy: Self.maximumReplyUTF8Bytes,
            limitedBy: utf8.endIndex
        ), limit != utf8.endIndex {
            return switch voiceCaption.role {
            case .user: "You completed a long voice caption."
            case .assistant: Self.longReplyAnnouncement
            }
        }
        return prefix + voiceCaption.text
    }
}

@MainActor
final class SystemConversationAccessibilityAnnouncer: ConversationAccessibilityAnnouncing {
    func announce(_ message: String) {
        post(SystemConversationAccessibilityAnnouncementText.notification(for: message))
    }

    func announceVoice(_ caption: LiveVoiceCaptionAnnouncement) {
        post(SystemConversationAccessibilityAnnouncementText.notification(for: caption))
    }

    private func post(_ message: String) {
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
    }
}
