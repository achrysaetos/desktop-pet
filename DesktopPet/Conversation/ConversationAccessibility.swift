import AppKit
import Combine
import Foundation

@MainActor
protocol ConversationAccessibilityAnnouncing: AnyObject {
    func announce(_ message: String)
}

@MainActor
final class AppKitConversationAccessibilityAnnouncer: ConversationAccessibilityAnnouncing {
    func announce(_ message: String) {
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

enum ConversationAnnouncementText {
    static func bounded(_ value: String) -> String {
        let normalized = value
            .split(whereSeparator: \Character.isWhitespace)
            .joined(separator: " ")
        var result = ""
        var graphemeCount = 0
        var byteCount = 0
        for character in normalized {
            let bytes = String(character).utf8.count
            guard
                graphemeCount < ConversationExcerptPolicy.graphemeLimit,
                byteCount + bytes <= ConversationExcerptPolicy.utf8ByteLimit
            else { break }
            result.append(character)
            graphemeCount += 1
            byteCount += bytes
        }
        return result
    }
}

@MainActor
final class ConversationAccessibilityObserver {
    private static let attentionMessages: Set<String> = [
        "Approval needed — open Activity.",
        "Input needed — open Activity.",
        "Attention needed — open Activity.",
    ]

    private let announcer: any ConversationAccessibilityAnnouncing
    private var announcedResponseIDs: Set<UUID>
    private var currentAttentionText: String?
    private var cancellables: Set<AnyCancellable> = []
    private var disposed = false

    init(
        model: ConversationSurfaceModel,
        announcer: any ConversationAccessibilityAnnouncing
    ) {
        self.announcer = announcer
        announcedResponseIDs = Set(
            model.displayMessages.compactMap { message in
                message.kind == .response && message.finalizedAt != nil ? message.id : nil
            }
        )
        currentAttentionText = Self.attentionText(in: model.displayMessages)

        model.$displayMessages
            .dropFirst()
            .sink { [weak self] messages in
                self?.consume(messages)
            }
            .store(in: &cancellables)
    }

    func dispose() {
        guard !disposed else { return }
        disposed = true
        cancellables.removeAll()
        announcedResponseIDs.removeAll()
        currentAttentionText = nil
    }

    private func consume(_ messages: [ConversationDisplayMessage]) {
        guard !disposed else { return }
        let liveIDs = Set(messages.map(\.id))
        announcedResponseIDs.formIntersection(liveIDs)

        for message in messages where message.kind == .response && message.finalizedAt != nil {
            guard announcedResponseIDs.insert(message.id).inserted else { continue }
            let text = ConversationAnnouncementText.bounded(message.text)
            if !text.isEmpty { announcer.announce(text) }
        }

        let attentionText = Self.attentionText(in: messages)
        if attentionText != currentAttentionText, let attentionText {
            announcer.announce(ConversationAnnouncementText.bounded(attentionText))
        }
        currentAttentionText = attentionText
    }

    private static func attentionText(
        in messages: [ConversationDisplayMessage]
    ) -> String? {
        messages
            .last(where: { message in
                message.kind == .status && attentionMessages.contains(message.text)
            })?
            .text
    }
}
