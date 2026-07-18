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

    func testPrunesDisappearedMessageIDsAndAnnouncesReappearance() {
        var tracker = ConversationAccessibilityAnnouncementTracker()
        let now = Date(timeIntervalSinceReferenceDate: 8_100)
        let id = UUID()
        let completed = ConversationDisplayMessage(
            id: id,
            text: "Reply complete.",
            createdAt: now,
            finalizedAt: now,
            opacity: 1
        )

        XCTAssertEqual(tracker.newAnnouncements(in: [completed]), ["Reply complete."])
        XCTAssertTrue(tracker.newAnnouncements(in: [completed]).isEmpty)
        XCTAssertTrue(tracker.newAnnouncements(in: []).isEmpty)

        var reappeared = completed
        reappeared.text = "A later reply."
        XCTAssertEqual(tracker.newAnnouncements(in: [reappeared]), ["A later reply."])
    }
}
