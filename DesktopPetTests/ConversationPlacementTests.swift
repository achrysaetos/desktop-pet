import AppKit
import XCTest
@testable import DesktopPet

final class ConversationPlacementTests: XCTestCase {
    private let visibleFrame = NSRect(x: 0, y: 0, width: 1_000, height: 900)
    private let surfaceSize = NSSize(width: 300, height: 120)

    func testAboveIsPreferredForEveryCharacterSizeWhenCompleteSurfaceFits() {
        for scale in CharacterScale.allCases {
            let characterFrame = NSRect(
                x: 400,
                y: 250,
                width: scale.windowSize.width,
                height: scale.windowSize.height
            )

            let placement = CharacterPlacement.conversationPlacement(
                surfaceSize: surfaceSize,
                characterFrame: characterFrame,
                visibleFrame: visibleFrame
            )

            XCTAssertEqual(placement.side, .above, "\(scale)")
            XCTAssertEqual(
                placement.frame.minY,
                characterFrame.maxY + CharacterPlacement.conversationGap,
                accuracy: 0.000_001,
                "\(scale)"
            )
            XCTAssertEqual(placement.frame.size, surfaceSize, "\(scale)")
        }
    }

    func testBelowIsUsedWhenAboveCannotFitAndCompleteSurfaceFitsBelow() {
        let characterFrame = NSRect(x: 390, y: 700, width: 220, height: 180)

        let placement = CharacterPlacement.conversationPlacement(
            surfaceSize: surfaceSize,
            characterFrame: characterFrame,
            visibleFrame: visibleFrame
        )

        XCTAssertEqual(placement.side, .below)
        XCTAssertEqual(
            placement.frame.maxY,
            characterFrame.minY - CharacterPlacement.conversationGap,
            accuracy: 0.000_001
        )
    }

    func testHorizontalCenteringClampsCompleteSurfaceToVisibleInset() {
        let left = CharacterPlacement.conversationPlacement(
            surfaceSize: surfaceSize,
            characterFrame: NSRect(x: -80, y: 200, width: 160, height: 256),
            visibleFrame: visibleFrame
        )
        let right = CharacterPlacement.conversationPlacement(
            surfaceSize: surfaceSize,
            characterFrame: NSRect(x: 950, y: 200, width: 280, height: 448),
            visibleFrame: visibleFrame
        )

        XCTAssertEqual(left.frame.minX, CharacterPlacement.conversationVisibleInset)
        XCTAssertEqual(
            right.frame.maxX,
            visibleFrame.maxX - CharacterPlacement.conversationVisibleInset
        )
    }

    func testNeitherSideFitsChoosesMoreRoomThenClampsInsideInset() {
        let constrained = NSRect(x: 0, y: 0, width: 600, height: 400)
        let placement = CharacterPlacement.conversationPlacement(
            surfaceSize: NSSize(width: 300, height: 250),
            characterFrame: NSRect(x: 190, y: 80, width: 220, height: 180),
            visibleFrame: constrained
        )

        XCTAssertEqual(placement.side, .above)
        XCTAssertGreaterThanOrEqual(
            placement.frame.minY,
            constrained.minY + CharacterPlacement.conversationVisibleInset
        )
        XCTAssertLessThanOrEqual(
            placement.frame.maxY,
            constrained.maxY - CharacterPlacement.conversationVisibleInset
        )
    }

    func testNeitherSideTiePrefersAbove() {
        let constrained = NSRect(x: 0, y: 0, width: 600, height: 400)
        let placement = CharacterPlacement.conversationPlacement(
            surfaceSize: NSSize(width: 300, height: 200),
            characterFrame: NSRect(x: 190, y: 150, width: 220, height: 100),
            visibleFrame: constrained
        )

        XCTAssertEqual(placement.side, .above)
        XCTAssertEqual(
            placement.frame.maxY,
            constrained.maxY - CharacterPlacement.conversationVisibleInset
        )
    }

    func testCompleteFrameAlwaysHonorsTwelvePointVisibleInset() {
        let placement = CharacterPlacement.conversationPlacement(
            surfaceSize: NSSize(width: 300, height: 350),
            characterFrame: NSRect(x: 5, y: 180, width: 280, height: 448),
            visibleFrame: visibleFrame
        )
        let inset = visibleFrame.insetBy(
            dx: CharacterPlacement.conversationVisibleInset,
            dy: CharacterPlacement.conversationVisibleInset
        )

        XCTAssertTrue(inset.contains(placement.frame))
    }
}
