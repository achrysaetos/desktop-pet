import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class CharacterInteractionTests: XCTestCase {
    func testDragBeginsAtExactlyFourPointsAndSuppressesClick() {
        var interaction = CharacterInteractionStateMachine()
        interaction.begin(at: NSPoint(x: 20, y: 30))

        XCTAssertNil(interaction.drag(to: NSPoint(x: 23.99, y: 30)))
        XCTAssertEqual(
            interaction.drag(to: NSPoint(x: 24, y: 30)),
            NSPoint(x: 4, y: 0)
        )
        XCTAssertEqual(
            interaction.drag(to: NSPoint(x: 27, y: 32)),
            NSPoint(x: 3, y: 2)
        )
        XCTAssertFalse(interaction.end())
    }

    func testReleaseBeforeThresholdIsSingleClick() {
        var interaction = CharacterInteractionStateMachine()
        interaction.begin(at: NSPoint(x: 0, y: 0))

        XCTAssertNil(interaction.drag(to: NSPoint(x: 2, y: 2)))
        XCTAssertTrue(interaction.end())
        XCTAssertFalse(interaction.end())
    }

    func testHoverIsForwardedAtNoMoreThanThirtyHertz() {
        var interaction = CharacterInteractionStateMachine()

        XCTAssertTrue(interaction.shouldForwardHover(at: 10))
        XCTAssertFalse(interaction.shouldForwardHover(at: 10.02))
        XCTAssertTrue(interaction.shouldForwardHover(at: 10 + (1.0 / 30.0)))
        interaction.resetHoverThrottle()
        XCTAssertTrue(interaction.shouldForwardHover(at: 10.001))
    }

    func testCharacterPanelIsTransparentNonactivatingAndAllSpaces() {
        let renderer = NSView(frame: .zero)
        let panel = CharacterPanel(
            frame: NSRect(origin: .zero, size: CharacterScale.medium.windowSize),
            rendererView: renderer
        )

        XCTAssertTrue(panel.styleMask.contains(.borderless))
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertEqual(panel.level, .floating)
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(panel.isOpaque)
        XCTAssertEqual(panel.backgroundColor, .clear)
        XCTAssertFalse(panel.hasShadow)
        XCTAssertEqual(panel.frame.size, CharacterScale.medium.windowSize)
        XCTAssertTrue(panel.contentView?.subviews.last === panel.interactionOverlay)
        XCTAssertEqual(PetPanelController.panelSize, CharacterPlacement.panelSize)
    }

    func testCharacterPanelCanSwapToAMeaningfulVisibleFallback() {
        let renderer = NSView(frame: .zero)
        let panel = CharacterPanel(
            frame: NSRect(origin: .zero, size: CharacterScale.medium.windowSize),
            rendererView: renderer
        )
        let fallback = CharacterNativeFallbackView(frame: .zero)

        panel.installRendererView(fallback)

        XCTAssertNil(renderer.superview)
        XCTAssertTrue(panel.rendererView === fallback)
        XCTAssertTrue(panel.contentView?.subviews.last === panel.interactionOverlay)
        XCTAssertEqual(fallback.accessibilityLabel(), "Desktop Pet character unavailable")
        let labels = fallback.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        XCTAssertTrue(labels.contains("Desktop Pet"))
        XCTAssertTrue(labels.contains("Character unavailable"))
        XCTAssertTrue(fallback.subviews.contains { $0 is NSImageView })
    }

    func testInteractionOverlayExposesOpenAccessibilityAction() {
        let overlay = CharacterInteractionOverlay(frame: .zero)
        let delegate = InteractionDelegateSpy()
        overlay.delegate = delegate

        XCTAssertEqual(overlay.accessibilityRole(), .button)
        XCTAssertEqual(overlay.accessibilityLabel(), "Desktop Pet character")
        XCTAssertEqual(overlay.accessibilityHelp(), "Open the Desktop Pet panel")
        XCTAssertTrue(overlay.accessibilityPerformPress())
        XCTAssertEqual(delegate.requestOpenCount, 1)
        XCTAssertEqual(delegate.toggleCount, 0)
    }

    func testStatusMenuContainsRequiredCommandsAndSafeContextSubset() {
        XCTAssertEqual(
            CharacterMenuCommand.statusCommands,
            [
                .openPanel,
                .clickThrough,
                .pauseAnimations,
                .reduceMotion,
                .character,
                .size,
                .retryCharacter,
                .resetPosition,
                .quit,
            ]
        )
        XCTAssertEqual(
            CharacterMenuCommand.contextCommands,
            [
                .openPanel,
                .clickThrough,
                .pauseAnimations,
                .reduceMotion,
                .retryCharacter,
                .resetPosition,
            ]
        )
    }

    func testCoordinatorMapsPreferencesToRendererConfiguration() {
        var preferences = CharacterPreferences(
            avatar: .male,
            scale: .large,
            pausedAnimations: true,
            forceReducedMotion: false
        )
        XCTAssertEqual(
            CharacterCoordinator.snapshotConfiguration(
                preferences: preferences,
                panelSide: .left,
                systemReducedMotion: true
            ),
            CharacterSnapshotConfiguration(
                reducedMotion: true,
                renderPolicy: .suspended,
                avatar: .male,
                scale: .large,
                panelSide: .left
            )
        )

        preferences.pausedAnimations = false
        preferences.forceReducedMotion = true
        XCTAssertEqual(
            CharacterCoordinator.snapshotConfiguration(
                preferences: preferences,
                panelSide: nil,
                systemReducedMotion: false
            ).renderPolicy,
            .active
        )
        XCTAssertTrue(
            CharacterCoordinator.snapshotConfiguration(
                preferences: preferences,
                panelSide: nil,
                systemReducedMotion: false
            ).reducedMotion
        )
    }

    func testRetryCommandIsConditionalForBothMenus() {
        XCTAssertFalse(
            CharacterCoordinator.visibleCommands(
                CharacterMenuCommand.statusCommands,
                rendererStatus: .ready
            ).contains(.retryCharacter)
        )
        XCTAssertTrue(
            CharacterCoordinator.visibleCommands(
                CharacterMenuCommand.contextCommands,
                rendererStatus: .fallback
            ).contains(.retryCharacter)
        )
        XCTAssertFalse(
            CharacterCoordinator.visibleCommands(
                CharacterMenuCommand.contextCommands,
                rendererStatus: .fallback,
                retryAvailable: false
            ).contains(.retryCharacter)
        )
    }
}

@MainActor
private final class InteractionDelegateSpy: CharacterInteractionOverlayDelegate {
    private(set) var toggleCount = 0
    private(set) var requestOpenCount = 0

    func characterInteractionOverlayDidTogglePanel(_ overlay: CharacterInteractionOverlay) {
        toggleCount += 1
    }

    func characterInteractionOverlayDidRequestOpenPanel(_ overlay: CharacterInteractionOverlay) {
        requestOpenCount += 1
    }

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didDragBy delta: NSPoint
    ) {}

    func characterInteractionOverlay(
        _ overlay: CharacterInteractionOverlay,
        didHoverAt point: NSPoint?
    ) {}

    func characterInteractionOverlayRequestedMenu(
        _ overlay: CharacterInteractionOverlay,
        event: NSEvent
    ) {}
}
