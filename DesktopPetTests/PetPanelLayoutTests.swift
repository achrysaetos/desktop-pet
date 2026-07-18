import AppKit
import XCTest
@testable import DesktopPet

final class PetPanelLayoutTests: XCTestCase {
    func testGeometryClampsSizeAndOriginInsideVisibleInset() {
        let frame = PetPanelGeometry.frame(
            preferredSize: NSSize(width: 420, height: 640),
            proposedOrigin: NSPoint(x: -200, y: 1_000),
            visibleFrame: NSRect(x: 0, y: 0, width: 800, height: 600)
        )

        XCTAssertEqual(frame, NSRect(x: 12, y: 12, width: 420, height: 576))
    }

    func testViewStateKeepsAttentionConditionalAndActivityCollapsed() {
        let quiet = PetPanelViewState(hasAttention: false)
        XCTAssertEqual(
            quiet.sections,
            [.header, .task, .character, .activity, .footer]
        )
        XCTAssertFalse(quiet.isActivityExpanded)

        let attention = PetPanelViewState(hasAttention: true)
        XCTAssertEqual(
            attention.sections,
            [.header, .attention, .task, .character, .activity, .footer]
        )
    }
}
