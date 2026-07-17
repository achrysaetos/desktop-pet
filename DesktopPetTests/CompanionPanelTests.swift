import AppKit
import XCTest
@testable import DesktopPet

@MainActor
final class CompanionPanelTests: XCTestCase {
    func testCharacterPanelIsAlwaysPresentButNeverKey() {
        let panel = CharacterPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 360)
        )

        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.canHide)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertTrue(panel.collectionBehavior.contains(.stationary))
    }

    func testControlsPanelAloneCanBecomeKey() {
        let panel = ControlsPanel(
            contentRect: NSRect(x: 0, y: 0, width: 376, height: 640)
        )

        XCTAssertTrue(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertFalse(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(panel.collectionBehavior.contains(.fullScreenAuxiliary))
    }

    func testCompanionControllerAlwaysShowsCharacterAndRestoresHiddenControls() async {
        let visibleFrame = NSRect(x: 0, y: 0, width: 1_200, height: 900)
        let store = CompanionPreferencesStore(
            PetPreferences(
                characterOriginX: 100,
                characterOriginY: 400,
                controlsHidden: true,
                characterSize: .medium
            )
        )
        let preferences = PetPreferencesController(store: store)
        let session = PetSession(preferencesController: preferences)
        let controller = CompanionWindowController(
            session: session,
            preferencesController: preferences,
            hostFactory: { nil },
            visibleFrames: { [visibleFrame] },
            fallbackVisibleFrame: { visibleFrame }
        )

        XCTAssertEqual(
            controller.characterPanel.frame,
            NSRect(x: 100, y: 400, width: 240, height: 360)
        )
        XCTAssertEqual(
            controller.controlsPanel.frame,
            NSRect(x: 348, y: 120, width: 376, height: 640)
        )

        controller.show()
        XCTAssertTrue(controller.characterPanel.isVisible)
        XCTAssertFalse(controller.controlsPanel.isVisible)

        controller.handleCharacterClick()
        XCTAssertFalse(preferences.preferences.controlsHidden)
        XCTAssertTrue(controller.controlsPanel.isVisible)

        controller.handleCharacterClick()
        XCTAssertTrue(preferences.preferences.controlsHidden)
        XCTAssertFalse(controller.controlsPanel.isVisible)
        XCTAssertTrue(controller.characterPanel.isVisible)

        await controller.shutdown()
        XCTAssertFalse(controller.characterPanel.isVisible)
        XCTAssertFalse(controller.controlsPanel.isVisible)
    }

    func testCompanionControllerShutdownIsIdempotent() async {
        let visibleFrame = NSRect(x: 0, y: 0, width: 1_200, height: 900)
        let store = CompanionPreferencesStore(PetPreferences())
        let preferences = PetPreferencesController(store: store)
        let controller = CompanionWindowController(
            session: PetSession(preferencesController: preferences),
            preferencesController: preferences,
            hostFactory: { nil },
            visibleFrames: { [visibleFrame] },
            fallbackVisibleFrame: { visibleFrame }
        )
        controller.show()

        await controller.shutdown()
        await controller.shutdown()

        XCTAssertFalse(controller.characterPanel.isVisible)
        XCTAssertFalse(controller.controlsPanel.isVisible)
    }

    func testClickThroughOnlyAffectsCharacterPanelAndExpires() async {
        let now = Date(timeIntervalSinceReferenceDate: 2_000)
        let visibleFrame = NSRect(x: 0, y: 0, width: 1_200, height: 900)
        let preferences = PetPreferencesController(
            store: CompanionPreferencesStore(PetPreferences())
        )
        let controller = CompanionWindowController(
            session: PetSession(preferencesController: preferences),
            preferencesController: preferences,
            hostFactory: { nil },
            visibleFrames: { [visibleFrame] },
            fallbackVisibleFrame: { visibleFrame }
        )

        preferences.setClickThrough(true, now: now)
        controller.refreshEphemeralState(at: now)
        XCTAssertTrue(controller.characterPanel.ignoresMouseEvents)
        XCTAssertFalse(controller.controlsPanel.ignoresMouseEvents)

        controller.refreshEphemeralState(
            at: CharacterClickThroughPolicy.deadline(startingAt: now)
        )
        XCTAssertFalse(controller.characterPanel.ignoresMouseEvents)
        XCTAssertFalse(preferences.isClickThrough)
        await controller.shutdown()
    }

    func testCharacterPressButtonNotifiesOwnerAtMouseDownBoundary() {
        let button = CharacterPressButton()
        var pressCount = 0
        button.onPress = { pressCount += 1 }

        button.notifyPress()

        XCTAssertEqual(pressCount, 1)
    }
}

private final class CompanionPreferencesStore: PetPreferencesStoring, @unchecked Sendable {
    private var preferences: PetPreferences

    init(_ preferences: PetPreferences) {
        self.preferences = preferences
    }

    func load() -> PetPreferences { preferences }
    func save(_ preferences: PetPreferences) { self.preferences = preferences }
}
