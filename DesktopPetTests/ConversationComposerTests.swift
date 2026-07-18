import AppKit
import XCTest
@testable import DesktopPet

final class ConversationComposerTests: XCTestCase {
    func testCommandReturnSubmitsEscapeCancelsAndReturnRemainsAParagraphBreak() {
        XCTAssertEqual(
            ConversationComposerKeyAction.resolve(
                characters: "\r",
                modifiers: [.command]
            ),
            .submit
        )
        XCTAssertEqual(
            ConversationComposerKeyAction.resolve(
                characters: "\u{1b}",
                modifiers: []
            ),
            .cancel
        )
        XCTAssertNil(
            ConversationComposerKeyAction.resolve(
                characters: "\r",
                modifiers: []
            )
        )
    }

    func testAvailabilityDistinguishesSendSteerAndExternalTurns() {
        let ready = ConversationComposerInputs(
            isConnected: true,
            hasTask: true,
            isSwitchingTask: false,
            isSubmitting: false,
            isTurnActive: false,
            petOwnsTurn: false
        )
        XCTAssertEqual(ready.availability, .enabled(.send))

        var active = ready
        active.isTurnActive = true
        active.petOwnsTurn = true
        XCTAssertEqual(active.availability, .enabled(.steer))

        active.petOwnsTurn = false
        XCTAssertEqual(
            active.availability,
            .unavailable("This task is active elsewhere. Open Activity for details.")
        )
    }
}
