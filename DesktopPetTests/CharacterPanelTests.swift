import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class CharacterPanelTests: XCTestCase {
    func testVoiceMediaMountIsOnePointTransparentInertAndBelowInteractionOverlay() throws {
        let panel = makePanel()
        defer { panel.close() }
        let mediaView = NSView()

        panel.mountVoiceMediaView(mediaView)
        panel.contentView?.layoutSubtreeIfNeeded()

        let contentView = try XCTUnwrap(panel.contentView)
        XCTAssertTrue(mediaView.superview === contentView)
        XCTAssertEqual(mediaView.frame.size, NSSize(width: 1, height: 1))
        XCTAssertEqual(mediaView.alphaValue, 0)
        XCTAssertTrue(mediaView.isAccessibilityHidden())
        XCTAssertLessThan(
            try XCTUnwrap(contentView.subviews.firstIndex { $0 === mediaView }),
            try XCTUnwrap(contentView.subviews.firstIndex { $0 === panel.interactionOverlay })
        )
        XCTAssertTrue(
            contentView.hitTest(NSPoint(x: contentView.bounds.maxX - 0.5, y: 0.5))
                === panel.interactionOverlay
        )

        let constraints = contentView.constraints + mediaView.constraints
        XCTAssertTrue(constraints.contains { constraint in
            constraint.firstItem as? NSView === mediaView
                && constraint.firstAttribute == .width
                && constraint.constant == 1
        })
        XCTAssertTrue(constraints.contains { constraint in
            constraint.firstItem as? NSView === mediaView
                && constraint.firstAttribute == .height
                && constraint.constant == 1
        })
        XCTAssertTrue(constraints.contains { constraint in
            constraint.firstItem as? NSView === mediaView
                && constraint.firstAttribute == .trailing
                && constraint.secondItem as? NSView === contentView
                && constraint.secondAttribute == .trailing
        })
        XCTAssertTrue(constraints.contains { constraint in
            constraint.firstItem as? NSView === mediaView
                && constraint.firstAttribute == .bottom
                && constraint.secondItem as? NSView === contentView
                && constraint.secondAttribute == .bottom
        })
    }

    func testVoiceMediaMountSurvivesRendererReplacementAndPanelVisibilityChanges() {
        let panel = makePanel()
        defer { panel.close() }
        let mediaView = NSView()
        panel.mountVoiceMediaView(mediaView)

        panel.installRendererView(NSView())
        panel.orderOut(nil)
        panel.orderFrontRegardless()

        XCTAssertTrue(mediaView.superview === panel.contentView)
        XCTAssertTrue(panel.contentView?.subviews.contains { $0 === mediaView } == true)
    }

    func testSecondMountReplacesFirstByIdentityAndUnmountIsIdempotent() {
        let panel = makePanel()
        defer { panel.close() }
        let first = NSView()
        let second = NSView()

        panel.mountVoiceMediaView(first)
        panel.mountVoiceMediaView(second)

        XCTAssertNil(first.superview)
        XCTAssertTrue(second.superview === panel.contentView)

        panel.unmountVoiceMediaView(first)
        XCTAssertTrue(second.superview === panel.contentView)
        panel.unmountVoiceMediaView(second)
        panel.unmountVoiceMediaView(second)
        XCTAssertNil(second.superview)
    }

    func testPanelTeardownRemovesMountedMediaView() {
        let panel = makePanel()
        let mediaView = NSView()
        panel.mountVoiceMediaView(mediaView)

        panel.close()

        XCTAssertNil(mediaView.superview)
    }

    private func makePanel() -> CharacterPanel {
        CharacterPanel(
            frame: NSRect(x: 0, y: 0, width: 120, height: 120),
            rendererView: NSView()
        )
    }
}
