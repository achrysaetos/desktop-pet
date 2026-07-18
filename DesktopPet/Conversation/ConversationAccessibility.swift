import AppKit

@MainActor
protocol ConversationAccessibilityAnnouncing: AnyObject {
    func announce(_ message: String)
}

struct ConversationAccessibilityAnnouncementTracker {
    private var announcedMessageIDs: Set<UUID> = []

    mutating func newAnnouncements(
        in messages: [ConversationDisplayMessage]
    ) -> [String] {
        announcedMessageIDs.formIntersection(messages.map(\.id))
        return messages.compactMap { message in
            guard
                message.finalizedAt != nil,
                announcedMessageIDs.insert(message.id).inserted
            else { return nil }
            return message.text
        }
    }
}

@MainActor
final class SystemConversationAccessibilityAnnouncer: ConversationAccessibilityAnnouncing {
    func announce(_ message: String) {
        NSAccessibility.post(
            element: NSApplication.shared,
            notification: .announcementRequested,
            userInfo: [
                .announcement: "Desktop Pet says: \(message)",
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
    }
}
