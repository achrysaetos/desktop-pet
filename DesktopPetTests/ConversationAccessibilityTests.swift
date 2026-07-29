import XCTest
@testable import DesktopPet

final class ConversationAccessibilityTests: XCTestCase {
    func testAnnouncesOnlyNewlyFinalizedMessagesOnce() {
        var tracker = ConversationAccessibilityAnnouncementTracker()
        let now = Date(timeIntervalSinceReferenceDate: 8_000)
        let streaming = ConversationDisplayMessage(
            id: UUID(),
            text: "Still streaming",
            createdAt: now,
            finalizedAt: nil,
            opacity: 1
        )
        let completed = ConversationDisplayMessage(
            id: UUID(),
            text: "Reply complete.",
            createdAt: now,
            finalizedAt: now,
            opacity: 1
        )

        XCTAssertTrue(tracker.newAnnouncements(in: [streaming]).isEmpty)
        XCTAssertEqual(tracker.newAnnouncements(in: [streaming, completed]), ["Reply complete."])

        var fading = completed
        fading.opacity = 0.5
        XCTAssertTrue(tracker.newAnnouncements(in: [fading]).isEmpty)
    }

    func testTrackerReturnsACompletedLongReplyVerbatim() {
        var tracker = ConversationAccessibilityAnnouncementTracker()
        let now = Date(timeIntervalSinceReferenceDate: 8_100)
        let reply = String(repeating: "long reply ", count: 100)
        let completed = ConversationDisplayMessage(
            id: UUID(),
            text: reply,
            createdAt: now,
            finalizedAt: now,
            opacity: 1
        )

        XCTAssertEqual(tracker.newAnnouncements(in: [completed]), [reply])
    }

    func testSystemAnnouncementPrefixesAShortReply() {
        XCTAssertEqual(
            SystemConversationAccessibilityAnnouncementText.notification(for: "Reply complete."),
            "Desktop Pet says: Reply complete."
        )
    }

    func testSystemAnnouncementKeepsA512ByteASCIIReply() {
        let reply = String(repeating: "A", count: 512)

        XCTAssertEqual(
            SystemConversationAccessibilityAnnouncementText.notification(for: reply),
            "Desktop Pet says: \(reply)"
        )
    }

    func testSystemAnnouncementSummarizesA513ByteASCIIReply() {
        XCTAssertEqual(
            SystemConversationAccessibilityAnnouncementText.notification(
                for: String(repeating: "A", count: 513)
            ),
            "Desktop Pet completed a long reply."
        )
    }

    func testSystemAnnouncementSummarizesAMultibyteReplyBeyondBudget() {
        XCTAssertEqual(
            SystemConversationAccessibilityAnnouncementText.notification(
                for: String(repeating: "é", count: 257)
            ),
            "Desktop Pet completed a long reply."
        )
    }

    func testFinalVoiceReplyUsesOrdinaryMessageAnnouncementExactlyOnce() throws {
        var voice = ConversationVoiceProjection()
        var tracker = ConversationAccessibilityAnnouncementTracker()
        let now = Date(timeIntervalSinceReferenceDate: 13_000)

        let streaming = try XCTUnwrap(
            voice.consume(
                LiveVoicePresentation(
                    state: .speaking(muted: false),
                    userCaption: nil,
                    assistantCaption: LiveVoiceCaption(
                        role: .assistant,
                        text: "Streaming",
                        isFinal: false,
                        wasTruncated: false,
                        revision: 1
                    )
                ),
                now: now
            )
        )
        XCTAssertTrue(tracker.newAnnouncements(in: [streaming]).isEmpty)

        let final = try XCTUnwrap(
            voice.consume(
                LiveVoicePresentation(
                    state: .speaking(muted: false),
                    userCaption: nil,
                    assistantCaption: LiveVoiceCaption(
                        role: .assistant,
                        text: "Streaming complete.",
                        isFinal: true,
                        wasTruncated: false,
                        revision: 2
                    )
                ),
                now: now.addingTimeInterval(1)
            )
        )
        XCTAssertEqual(
            tracker.newAnnouncements(in: [final]),
            ["Streaming complete."]
        )
        XCTAssertTrue(tracker.newAnnouncements(in: [final]).isEmpty)
    }
}
