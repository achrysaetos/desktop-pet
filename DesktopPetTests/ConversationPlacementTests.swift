import AppKit
import XCTest
@testable import DesktopPet

final class ConversationPlacementTests: XCTestCase {
    func testPanelTargetProjectsHorizontalVerticalAndDiagonalRaysToCharacterBoundary() throws {
        let character = NSRect(x: 100, y: 200, width: 200, height: 100)

        XCTAssertEqual(
            try XCTUnwrap(
                CharacterPlacement.panelTarget(
                    characterFrame: character,
                    panelFrame: NSRect(x: 400, y: 200, width: 100, height: 100)
                )
            ),
            CharacterPanelTarget(x: 1, y: 0.5)
        )
        XCTAssertEqual(
            try XCTUnwrap(
                CharacterPlacement.panelTarget(
                    characterFrame: character,
                    panelFrame: NSRect(x: 150, y: 400, width: 100, height: 100)
                )
            ),
            CharacterPanelTarget(x: 0.5, y: 0)
        )
        XCTAssertEqual(
            try XCTUnwrap(
                CharacterPlacement.panelTarget(
                    characterFrame: character,
                    panelFrame: NSRect(x: 400, y: 325, width: 100, height: 100)
                )
            ),
            CharacterPanelTarget(x: 1, y: 0)
        )
    }

    func testPanelTargetUsesTopOriginForPanelsBelowTheCharacter() throws {
        let target = try XCTUnwrap(
            CharacterPlacement.panelTarget(
                characterFrame: NSRect(x: 100, y: 200, width: 200, height: 100),
                panelFrame: NSRect(x: 150, y: 0, width: 100, height: 100)
            )
        )

        XCTAssertEqual(target, CharacterPanelTarget(x: 0.5, y: 1))
    }

    func testPanelTargetRejectsEmptyNonfiniteCoincidentAndDegenerateFrames() {
        let character = NSRect(x: 100, y: 200, width: 200, height: 100)

        XCTAssertNil(
            CharacterPlacement.panelTarget(characterFrame: .zero, panelFrame: character)
        )
        XCTAssertNil(
            CharacterPlacement.panelTarget(
                characterFrame: character,
                panelFrame: NSRect(x: 0, y: 0, width: CGFloat.infinity, height: 10)
            )
        )
        XCTAssertNil(
            CharacterPlacement.panelTarget(
                characterFrame: character,
                panelFrame: NSRect(x: 100, y: 200, width: 200, height: 100)
            )
        )
        XCTAssertNil(
            CharacterPlacement.panelTarget(
                characterFrame: NSRect(x: 100, y: 200, width: 0, height: 100),
                panelFrame: character
            )
        )
    }

    func testPanelTargetRejectsFiniteFramesWhenDerivedGeometryOverflows() {
        let tiny = CGFloat.leastNonzeroMagnitude

        XCTAssertNil(
            CharacterPlacement.panelTarget(
                characterFrame: NSRect(x: -50, y: -50, width: 100, height: 100),
                panelFrame: NSRect(x: tiny, y: tiny, width: tiny, height: tiny)
            )
        )
    }

    func testResetPositionPlacesConversationAboveWithEighteenPercentOverlap() {
        let visible = NSRect(x: 0, y: 0, width: 1_600, height: 1_000)
        let characterSize = CharacterScale.medium.windowSize
        let characterFrame = NSRect(
            origin: CharacterPlacement.resetOrigin(size: characterSize, in: visible),
            size: characterSize
        )

        let placement = CharacterPlacement.conversationPlacement(
            surfaceSize: NSSize(width: 300, height: 80),
            characterFrame: characterFrame,
            visibleFrame: visible
        )

        XCTAssertEqual(placement.side, .above)
        XCTAssertEqual(placement.frame.origin.x, 1_288, accuracy: 0.001)
        XCTAssertEqual(placement.frame.origin.y, 888.64, accuracy: 0.001)
        XCTAssertEqual(placement.frame.size, NSSize(width: 300, height: 80))
    }

    func testPrefersCenteredPlacementAboveThenFallsBackBelow() {
        let visible = NSRect(x: 0, y: 0, width: 1_200, height: 900)
        let surface = NSSize(width: 300, height: 100)

        let above = CharacterPlacement.conversationPlacement(
            surfaceSize: surface,
            characterFrame: NSRect(x: 500, y: 300, width: 220, height: 352),
            visibleFrame: visible
        )
        XCTAssertEqual(above.side, .above)
        XCTAssertEqual(above.frame.origin.x, 460, accuracy: 0.001)
        XCTAssertEqual(above.frame.origin.y, 588.64, accuracy: 0.001)
        XCTAssertEqual(above.frame.size, surface)

        let below = CharacterPlacement.conversationPlacement(
            surfaceSize: surface,
            characterFrame: NSRect(x: 500, y: 650, width: 220, height: 240),
            visibleFrame: visible
        )
        XCTAssertEqual(below.side, .below)
        XCTAssertEqual(below.frame, NSRect(x: 460, y: 540, width: 300, height: 100))
    }

    func testClampsSurfaceSizeAndOriginOnAnUnusuallySmallScreen() {
        let placement = CharacterPlacement.conversationPlacement(
            surfaceSize: NSSize(width: 300, height: 200),
            characterFrame: NSRect(x: 100, y: 70, width: 50, height: 50),
            visibleFrame: NSRect(x: 0, y: 0, width: 250, height: 180)
        )

        XCTAssertEqual(placement.side, .above)
        XCTAssertEqual(placement.frame, NSRect(x: 12, y: 12, width: 226, height: 156))
    }
}
