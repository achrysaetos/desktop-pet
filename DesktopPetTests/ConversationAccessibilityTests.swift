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
}
