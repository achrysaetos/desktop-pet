import AppKit
import XCTest
@testable import DesktopPet

final class CompanionGeometryTests: XCTestCase {
    private let primary = NSRect(x: 0, y: 0, width: 1_200, height: 900)

    func testCharacterSizesAndRightPreferredAttachmentAreExact() {
        XCTAssertEqual(CompanionGeometry.characterSize(for: .small), NSSize(width: 192, height: 288))
        XCTAssertEqual(CompanionGeometry.characterSize(for: .medium), NSSize(width: 240, height: 360))
        XCTAssertEqual(CompanionGeometry.characterSize(for: .large), NSSize(width: 288, height: 432))

        let character = NSRect(x: 100, y: 400, width: 240, height: 360)
        let layout = CompanionGeometry.attachedLayout(
            characterFrame: character,
            visibleFrames: [primary],
            fallbackVisibleFrame: primary
        )

        XCTAssertEqual(layout.attachment, .right)
        XCTAssertEqual(layout.controlsFrame, NSRect(x: 348, y: 120, width: 376, height: 640))
    }

    func testAttachmentFallsBackLeftAndClampsVertically() {
        let character = NSRect(x: 900, y: 0, width: 240, height: 360)
        let layout = CompanionGeometry.attachedLayout(
            characterFrame: character,
            visibleFrames: [primary],
            fallbackVisibleFrame: primary
        )

        XCTAssertEqual(layout.attachment, .left)
        XCTAssertEqual(layout.controlsFrame, NSRect(x: 516, y: 0, width: 376, height: 640))
    }

    func testRestoreSupportsNegativeDisplaysAndClampsOffscreenOrigins() {
        let left = NSRect(x: -1_600, y: -100, width: 1_600, height: 900)
        let restored = CompanionGeometry.restoredCharacterFrame(
            savedOrigin: NSPoint(x: -1_590, y: 700),
            size: .medium,
            visibleFrames: [primary, left],
            fallbackVisibleFrame: primary
        )
        XCTAssertEqual(restored, NSRect(x: -1_590, y: 440, width: 240, height: 360))

        let recovered = CompanionGeometry.restoredCharacterFrame(
            savedOrigin: NSPoint(x: 9_000, y: 9_000),
            size: .medium,
            visibleFrames: [primary, left],
            fallbackVisibleFrame: primary
        )
        XCTAssertEqual(recovered.maxX, primary.maxX)
        XCTAssertEqual(recovered.maxY, primary.maxY)
    }

    func testResizePreservesCenterThenClampsToSelectedDisplay() {
        let original = NSRect(x: 900, y: 600, width: 192, height: 288)
        let resized = CompanionGeometry.resizedCharacterFrame(
            original,
            to: .large,
            visibleFrames: [primary],
            fallbackVisibleFrame: primary
        )

        XCTAssertEqual(resized.size, NSSize(width: 288, height: 432))
        XCTAssertEqual(resized.maxY, primary.maxY)
        XCTAssertEqual(resized.midX, original.midX)
    }

    func testTranslationCanCrossDisplaysAndAlwaysReturnsVisibleFrame() {
        let right = NSRect(x: 1_200, y: 200, width: 1_000, height: 800)
        let original = NSRect(x: 900, y: 300, width: 240, height: 360)
        let translated = CompanionGeometry.translatedCharacterFrame(
            original,
            by: NSSize(width: 500, height: 300),
            visibleFrames: [primary, right],
            fallbackVisibleFrame: primary
        )

        XCTAssertEqual(translated.origin, NSPoint(x: 1_400, y: 600))
        XCTAssertTrue(right.contains(NSPoint(x: translated.midX, y: translated.midY)))
    }

    func testRenderVisibilityIsPureAndDeduplicated() {
        var tracker = CharacterRenderVisibilityTracker()
        let visible = CharacterRenderEnvironment(
            panelOrdered: true,
            occlusionVisible: true,
            screenAwake: true,
            userSessionActive: true,
            terminating: false
        )

        XCTAssertEqual(tracker.update(visible), true)
        XCTAssertNil(tracker.update(visible))

        var occluded = visible
        occluded.occlusionVisible = false
        XCTAssertEqual(tracker.update(occluded), false)
        XCTAssertNil(tracker.update(occluded))

        var waking = occluded
        waking.occlusionVisible = true
        XCTAssertEqual(tracker.update(waking), true)

        var terminating = waking
        terminating.terminating = true
        XCTAssertEqual(tracker.update(terminating), false)
    }

    func testPointerGestureSeparatesClickFromDragPermanently() {
        let frame = NSRect(x: 100, y: 100, width: 240, height: 360)
        var click = CharacterDragGesture()
        click.begin(at: NSPoint(x: 20, y: 20), frame: frame)
        XCTAssertNil(click.update(to: NSPoint(x: 22, y: 22)))
        XCTAssertEqual(click.end(at: NSPoint(x: 22, y: 22)), .click)

        var drag = CharacterDragGesture()
        drag.begin(at: NSPoint(x: 20, y: 20), frame: frame)
        XCTAssertEqual(
            drag.update(to: NSPoint(x: 25, y: 20)),
            NSRect(x: 105, y: 100, width: 240, height: 360)
        )
        XCTAssertEqual(
            drag.update(to: NSPoint(x: 21, y: 20)),
            NSRect(x: 101, y: 100, width: 240, height: 360)
        )
        XCTAssertEqual(
            drag.end(at: NSPoint(x: 21, y: 20)),
            .dragged(NSRect(x: 101, y: 100, width: 240, height: 360))
        )
    }
}
