import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class ConversationPanelTests: XCTestCase {
    func testConversationPanelIsBorderlessFloatingAndCanFocusOnlyWhenNeeded() {
        let panel = ConversationPanel(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertEqual(panel.level, .floating)
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
    }

    func testRefocusRequiresSameWaitingTaskAndKeyPanel() {
        XCTAssertTrue(
            ConversationPanelRefocusPolicy.shouldRefocus(
                surfaceState: .waiting,
                panelIsKey: true,
                submittedTaskID: "task",
                currentTaskID: "task",
                hasAttention: false,
                isDisposed: false
            )
        )

        for inputs in [
            (ConversationSurfaceState.composing, true, "task", "task", false, false),
            (.waiting, false, "task", "task", false, false),
            (.waiting, true, "task", "replacement", false, false),
            (.waiting, true, "task", "task", true, false),
            (.waiting, true, "task", "task", false, true),
        ] {
            XCTAssertFalse(
                ConversationPanelRefocusPolicy.shouldRefocus(
                    surfaceState: inputs.0,
                    panelIsKey: inputs.1,
                    submittedTaskID: inputs.2,
                    currentTaskID: inputs.3,
                    hasAttention: inputs.4,
                    isDisposed: inputs.5
                )
            )
        }
    }

    func testComposerFocusEligibilityRequiresCurrentTaskAndLiveKeyPanel() {
        XCTAssertTrue(
            ConversationComposerFocusPolicy.isEligible(
                surfaceState: .composing,
                panelIsKey: true,
                requestedTaskID: "task",
                currentTaskID: "task",
                hasAttention: false,
                isDisposed: false
            )
        )

        for inputs in [
            (ConversationSurfaceState.waiting, true, "task", "task", false, false),
            (.composing, false, "task", "task", false, false),
            (.composing, true, "task", "replacement", false, false),
            (.composing, true, "task", "task", true, false),
            (.composing, true, "task", "task", false, true),
        ] {
            XCTAssertFalse(
                ConversationComposerFocusPolicy.isEligible(
                    surfaceState: inputs.0,
                    panelIsKey: inputs.1,
                    requestedTaskID: inputs.2,
                    currentTaskID: inputs.3,
                    hasAttention: inputs.4,
                    isDisposed: inputs.5
                )
            )
        }
    }
}
