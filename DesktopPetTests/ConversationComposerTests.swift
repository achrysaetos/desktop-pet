import AppKit
import SwiftUI
import XCTest
@testable import DesktopPet

final class ConversationComposerTests: XCTestCase {
    @MainActor
    func testReadOnlyComposerDisplaysVoiceTextWithoutAcceptingEdits() throws {
        let view = ConversationComposerTextView(
            text: .constant("Recognized speech"),
            height: .constant(ConversationBubbleMetrics.appKitLineHeight),
            focusRequest: 0,
            canFocus: false,
            isEditable: false,
            accessibilityLabel: "Live Voice transcript",
            onSubmit: { XCTFail("Read-only voice text must not submit.") },
            onCancel: {}
        )
        let host = NSHostingView(rootView: view)
        host.layoutSubtreeIfNeeded()
        let textView = try XCTUnwrap(
            firstDescendant(of: NSTextView.self, in: host)
        )

        XCTAssertEqual(textView.string, "Recognized speech")
        XCTAssertFalse(textView.isEditable)
        XCTAssertFalse(textView.isSelectable)
        XCTAssertEqual(
            textView.accessibilityLabel(),
            "Live Voice transcript"
        )
    }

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

    func testLongTextWithoutHardNewlineStaysOneLine() {
        XCTAssertEqual(
            ConversationComposerHeight.resolve(
                text: String(repeating: "ordinary wrapped text ", count: 30),
                lineHeight: 18
            ),
            18
        )
    }

    func testHardNewlinesGrowEditor() {
        XCTAssertEqual(
            ConversationComposerHeight.resolve(text: "one\ntwo\nthree", lineHeight: 18),
            54
        )
    }

    func testHardLineHeightCapsAtFourLines() {
        XCTAssertEqual(
            ConversationComposerHeight.resolve(
                text: "one\ntwo\nthree\nfour\nfive",
                lineHeight: 18
            ),
            72
        )
    }

    func testBubbleMetricsShareExactTypographyAndInsets() {
        XCTAssertEqual(ConversationBubbleMetrics.fontSize, 13.5)
        XCTAssertEqual(ConversationBubbleMetrics.horizontalInset, 13)
        XCTAssertEqual(ConversationBubbleMetrics.verticalInset, 10)
        XCTAssertEqual(ConversationBubbleMetrics.appKitFont.pointSize, 13.5)
        XCTAssertTrue(
            ConversationBubbleMetrics.appKitFont.familyName?.contains("Rounded") == true
        )
    }

    func testTrailingIconDoesNotIncreaseOneLineContentHeight() {
        XCTAssertLessThanOrEqual(
            ConversationBubbleMetrics.iconSize,
            ConversationBubbleMetrics.appKitLineHeight
        )
    }

    func testFocusExecutionRequiresFreshRequestAndCurrentEligibility() {
        XCTAssertTrue(
            ConversationComposerFocusPolicy.shouldFocus(
                focusRequest: 2,
                handledFocusRequest: 1,
                canFocus: true,
                windowIsKey: true
            )
        )

        for inputs in [
            (2, 2, true, true),
            (2, 1, false, true),
            (2, 1, true, false),
        ] {
            XCTAssertFalse(
                ConversationComposerFocusPolicy.shouldFocus(
                    focusRequest: inputs.0,
                    handledFocusRequest: inputs.1,
                    canFocus: inputs.2,
                    windowIsKey: inputs.3
                )
            )
        }
    }

    func testAvailabilityExplainsCurrentMenuBasedRecovery() {
        XCTAssertEqual(
            ConversationComposerInputs(
                isConnected: false,
                hasTask: false,
                isSwitchingTask: false,
                isSubmitting: false,
                isTurnActive: false
            ).availability,
            .unavailable("Desktop Pet is not connected.")
        )

        XCTAssertEqual(
            ConversationComposerInputs(
                isConnected: true,
                hasTask: false,
                isSwitchingTask: false,
                isSubmitting: false,
                isTurnActive: false
            ).availability,
            .unavailable("Choose a workspace from the Task menu.")
        )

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
            .unavailable("This task is active elsewhere.")
        )
    }

}

@MainActor
private func firstDescendant<View: NSView>(
    of type: View.Type,
    in root: NSView
) -> View? {
    if let match = root as? View { return match }
    for subview in root.subviews {
        if let match = firstDescendant(of: type, in: subview) { return match }
    }
    return nil
}
