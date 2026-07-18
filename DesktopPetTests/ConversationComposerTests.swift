import AppKit
import XCTest
@testable import DesktopPet

final class ConversationComposerTests: XCTestCase {
    func testReturnAndKeypadEnterSubmit() {
        for characters in ["\r", "\u{3}"] {
            XCTAssertEqual(
                ConversationComposerKeyAction.resolve(
                    characters: characters,
                    modifiers: [],
                    hasMarkedText: false
                ),
                .submit
            )
        }
    }

    func testShiftReturnPassesThroughForParagraphBreak() {
        XCTAssertNil(
            ConversationComposerKeyAction.resolve(
                characters: "\r",
                modifiers: [.shift],
                hasMarkedText: false
            )
        )
    }

    func testCommandReturnSubmits() {
        XCTAssertEqual(
            ConversationComposerKeyAction.resolve(
                characters: "\r",
                modifiers: [.command],
                hasMarkedText: false
            ),
            .submit
        )
    }

    func testEscapeCancels() {
        XCTAssertEqual(
            ConversationComposerKeyAction.resolve(
                characters: "\u{1b}",
                modifiers: [],
                hasMarkedText: false
            ),
            .cancel
        )
    }

    func testMarkedTextPassesThrough() {
        XCTAssertNil(
            ConversationComposerKeyAction.resolve(
                characters: "\r",
                modifiers: [],
                hasMarkedText: true
            )
        )
    }

    func testEditorHeightStartsAtOneLineAndCapsAtFour() {
        XCTAssertEqual(
            ConversationComposerHeight.resolve(contentHeight: 0, lineHeight: 18),
            18
        )
        XCTAssertEqual(
            ConversationComposerHeight.resolve(contentHeight: 54, lineHeight: 18),
            54
        )
        XCTAssertEqual(
            ConversationComposerHeight.resolve(contentHeight: 90, lineHeight: 18),
            72
        )
    }

    func testAvailabilityAllowsOnlyIdleSend() {
        let ready = ConversationComposerInputs(
            isConnected: true,
            hasTask: true,
            isSwitchingTask: false,
            isSubmitting: false,
            isTurnActive: false
        )
        XCTAssertEqual(ready.availability, .enabled(.send))

        var active = ready
        active.isTurnActive = true
        XCTAssertEqual(
            active.availability,
            .unavailable("This task is active elsewhere. Open Activity for details.")
        )
    }
}
