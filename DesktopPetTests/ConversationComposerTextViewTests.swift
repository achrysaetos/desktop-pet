import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class ConversationComposerTextViewTests: XCTestCase {
    func testComposerGrowsFromOneThroughFourLinesAndScrollsBeyondFour() {
        let composer = ConversationComposerTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 40))

        composer.text = "One"
        let oneLineHeight = composer.intrinsicContentSize.height
        composer.text = "One\nTwo\nThree\nFour"
        let fourLineHeight = composer.intrinsicContentSize.height
        composer.text = "One\nTwo\nThree\nFour\nFive\nSix"
        let sixLineHeight = composer.intrinsicContentSize.height

        XCTAssertGreaterThan(fourLineHeight, oneLineHeight)
        XCTAssertEqual(sixLineHeight, fourLineHeight, accuracy: 0.5)
        XCTAssertFalse(composer.hasVerticalScroller == false && composer.editor.isVerticallyResizable == false)
        XCTAssertTrue(composer.hasVerticalScroller)
    }

    func testComposerCountsSoftWrappedVisualLines() {
        let composer = ConversationComposerTextView(
            frame: NSRect(x: 0, y: 0, width: 120, height: 40)
        )
        composer.layoutSubtreeIfNeeded()
        composer.text = "Short"
        let oneLineHeight = composer.intrinsicContentSize.height

        composer.text = String(repeating: "wrapped words ", count: 8)
        composer.layoutSubtreeIfNeeded()

        XCTAssertGreaterThan(composer.intrinsicContentSize.height, oneLineHeight)
        XCTAssertTrue(composer.hasVerticalScroller)
    }

    func testPlainReturnInsertsNewlineWhileCommandReturnSubmits() throws {
        let composer = ConversationComposerTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 80))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 120),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.contentView = composer
        XCTAssertTrue(window.makeFirstResponder(composer.editor))
        composer.text = "Hello"
        var submitCount = 0
        composer.onSubmit = { submitCount += 1 }

        composer.editor.keyDown(with: try keyEvent(keyCode: 36, characters: "\r"))
        XCTAssertEqual(composer.text, "Hello\n")
        XCTAssertEqual(submitCount, 0)

        composer.editor.keyDown(
            with: try keyEvent(
                keyCode: 36,
                characters: "\r",
                modifiers: [.command]
            )
        )
        XCTAssertEqual(composer.text, "Hello\n")
        XCTAssertEqual(submitCount, 1)
    }

    func testEscapeCollapsesWithoutChangingDraft() throws {
        let composer = ConversationComposerTextView(frame: NSRect(x: 0, y: 0, width: 260, height: 40))
        composer.text = "Keep this draft"
        var collapseCount = 0
        composer.onCollapse = { collapseCount += 1 }

        composer.editor.keyDown(with: try keyEvent(keyCode: 53, characters: "\u{1b}"))

        XCTAssertEqual(collapseCount, 1)
        XCTAssertEqual(composer.text, "Keep this draft")
    }

    private func keyEvent(
        keyCode: UInt16,
        characters: String,
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: modifiers,
                timestamp: 1,
                windowNumber: 0,
                context: nil,
                characters: characters,
                charactersIgnoringModifiers: characters,
                isARepeat: false,
                keyCode: keyCode
            )
        )
    }
}
