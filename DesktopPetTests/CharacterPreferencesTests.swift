import AppKit
import XCTest
@testable import DesktopPet

final class CharacterPreferencesTests: XCTestCase {
    func testDefaultsAndAllValuesPersistInOneVersionedJSONPreference() throws {
        let suite = "CharacterPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsCharacterPreferencesStore(defaults: defaults)
        XCTAssertEqual(
            store.load(),
            CharacterPreferences(
                avatar: .female,
                scale: .medium,
                clickThrough: false,
                pausedAnimations: false,
                forceReducedMotion: false,
                nextDance: .arms
            )
        )

        let expected = CharacterPreferences(
            position: CharacterNormalizedPosition(x: 0.25, y: 0.75),
            screenNumber: 7,
            avatar: .male,
            scale: .large,
            clickThrough: true,
            pausedAnimations: true,
            forceReducedMotion: true,
            lastCelebrationTime: Date(timeIntervalSince1970: 1234),
            nextDance: .snake
        )
        XCTAssertTrue(store.save(expected))
        XCTAssertEqual(store.load(), expected)
        XCTAssertNotNil(defaults.data(forKey: UserDefaultsCharacterPreferencesStore.key))
        XCTAssertEqual(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix("pet.character") }, [
            UserDefaultsCharacterPreferencesStore.key,
        ])
    }

    func testCharacterSizesAreExact() {
        XCTAssertEqual(CharacterScale.small.windowSize, NSSize(width: 160, height: 256))
        XCTAssertEqual(CharacterScale.medium.windowSize, NSSize(width: 220, height: 352))
        XCTAssertEqual(CharacterScale.large.windowSize, NSSize(width: 280, height: 448))
    }

    func testLaunchResetClearsOnlySessionControls() throws {
        var preferences = CharacterPreferences(
            position: try XCTUnwrap(CharacterNormalizedPosition(x: 0.25, y: 0.75)),
            screenNumber: 7,
            avatar: .male,
            scale: .large,
            clickThrough: true,
            pausedAnimations: true,
            forceReducedMotion: true,
            lastCelebrationTime: Date(timeIntervalSince1970: 1234),
            nextDance: .snake
        )

        XCTAssertTrue(preferences.resetLaunchControls())
        XCTAssertFalse(preferences.clickThrough)
        XCTAssertFalse(preferences.pausedAnimations)
        XCTAssertFalse(preferences.forceReducedMotion)
        XCTAssertEqual(preferences.position, CharacterNormalizedPosition(x: 0.25, y: 0.75))
        XCTAssertEqual(preferences.screenNumber, 7)
        XCTAssertEqual(preferences.avatar, .male)
        XCTAssertEqual(preferences.scale, .large)
        XCTAssertEqual(preferences.lastCelebrationTime, Date(timeIntervalSince1970: 1234))
        XCTAssertEqual(preferences.nextDance, .snake)
        XCTAssertFalse(preferences.resetLaunchControls())
    }

    func testNormalizedPlacementUsesVisibleTravelAndClamps() throws {
        let screen = CharacterScreenGeometry(
            number: 1,
            frame: NSRect(x: 0, y: 0, width: 1200, height: 900),
            visibleFrame: NSRect(x: 20, y: 40, width: 1160, height: 820)
        )
        let size = NSSize(width: 220, height: 352)
        let normalized = try XCTUnwrap(
            CharacterPlacement.normalizedPosition(
                for: NSPoint(x: 490, y: 274),
                size: size,
                in: screen.visibleFrame
            )
        )
        XCTAssertEqual(normalized.x, 0.5, accuracy: 0.0001)
        XCTAssertEqual(normalized.y, 0.5, accuracy: 0.0001)
        XCTAssertEqual(
            CharacterPlacement.origin(for: normalized, size: size, in: screen.visibleFrame),
            NSPoint(x: 490, y: 274)
        )
        XCTAssertEqual(
            CharacterPlacement.clampedOrigin(
                NSPoint(x: -500, y: 5000),
                size: size,
                in: screen.visibleFrame
            ),
            NSPoint(x: 20, y: 508)
        )
    }

    func testScreenResolutionUsesIdentityThenGreatestIntersectionThenMain() throws {
        let left = CharacterScreenGeometry(
            number: 1,
            frame: NSRect(x: 0, y: 0, width: 1000, height: 800),
            visibleFrame: NSRect(x: 0, y: 0, width: 1000, height: 760)
        )
        let right = CharacterScreenGeometry(
            number: 2,
            frame: NSRect(x: 1000, y: 0, width: 1000, height: 800),
            visibleFrame: NSRect(x: 1000, y: 0, width: 1000, height: 760)
        )
        let screens = [left, right]
        let reference = NSRect(x: 900, y: 100, width: 400, height: 400)

        XCTAssertEqual(
            CharacterPlacement.resolveScreen(
                savedNumber: 1,
                referenceFrame: reference,
                screens: screens,
                mainScreenNumber: 2
            ),
            left
        )
        XCTAssertEqual(
            CharacterPlacement.resolveScreen(
                savedNumber: 99,
                referenceFrame: reference,
                screens: screens,
                mainScreenNumber: 1
            ),
            right
        )
        XCTAssertEqual(
            CharacterPlacement.resolveScreen(
                savedNumber: nil,
                referenceFrame: nil,
                screens: screens,
                mainScreenNumber: 2
            ),
            right
        )
    }

    func testResetAndPanelPlacementUseExactOffsetsSizeGapAndSide() throws {
        let visible = NSRect(x: 0, y: 0, width: 1600, height: 1000)
        XCTAssertEqual(
            CharacterPlacement.resetOrigin(
                size: CharacterScale.medium.windowSize,
                in: visible
            ),
            NSPoint(x: 1356, y: 600)
        )

        let rightCharacter = NSRect(x: 1200, y: 500, width: 220, height: 352)
        let rightPlacement = CharacterPlacement.panelPlacement(
            characterFrame: rightCharacter,
            visibleFrame: visible
        )
        XCTAssertEqual(rightPlacement.side, .left)
        XCTAssertEqual(rightPlacement.frame, NSRect(x: 768, y: 212, width: 420, height: 640))

        let leftCharacter = NSRect(x: 100, y: 700, width: 220, height: 352)
        let leftPlacement = CharacterPlacement.panelPlacement(
            characterFrame: leftCharacter,
            visibleFrame: visible
        )
        XCTAssertEqual(leftPlacement.side, .right)
        XCTAssertEqual(leftPlacement.frame, NSRect(x: 332, y: 360, width: 420, height: 640))
    }

    func testLegacyPositionClearsOnlyAfterNormalizedSaveSucceeds() throws {
        let screen = CharacterScreenGeometry(
            number: 9,
            frame: NSRect(x: 0, y: 0, width: 1000, height: 800),
            visibleFrame: NSRect(x: 0, y: 0, width: 1000, height: 760)
        )
        let legacy = FakeLegacyCharacterPosition(origin: NSPoint(x: 700, y: 300))
        let failingStore = FakeCharacterPreferencesStore(saveSucceeds: false)

        let failed = CharacterPreferencesMigration.loadAndMigrate(
            store: failingStore,
            legacy: legacy,
            characterSize: CharacterScale.medium.windowSize,
            screens: [screen],
            mainScreenNumber: 9
        )
        XCTAssertNotNil(failed.position)
        XCTAssertEqual(failed.screenNumber, 9)
        XCTAssertFalse(legacy.wasCleared)

        let succeedingStore = FakeCharacterPreferencesStore(saveSucceeds: true)
        let migrated = CharacterPreferencesMigration.loadAndMigrate(
            store: succeedingStore,
            legacy: legacy,
            characterSize: CharacterScale.medium.windowSize,
            screens: [screen],
            mainScreenNumber: 9
        )
        let normalized = try XCTUnwrap(migrated.position)
        XCTAssertEqual(normalized.x, 0.8974358974, accuracy: 0.0000000001)
        XCTAssertEqual(normalized.y, 0.7352941176, accuracy: 0.0000000001)
        XCTAssertEqual(succeedingStore.saved, migrated)
        XCTAssertTrue(legacy.wasCleared)
    }

    func testExistingNormalizedPositionRetiresObsoleteLegacyCoordinates() throws {
        let expected = CharacterPreferences(
            position: try XCTUnwrap(CharacterNormalizedPosition(x: 0.2, y: 0.8)),
            screenNumber: 4
        )
        let store = FakeCharacterPreferencesStore(
            loaded: expected,
            saveSucceeds: true
        )
        let legacy = FakeLegacyCharacterPosition(origin: NSPoint(x: 10, y: 20))

        let loaded = CharacterPreferencesMigration.loadAndMigrate(
            store: store,
            legacy: legacy,
            characterSize: CharacterScale.medium.windowSize,
            screens: [],
            mainScreenNumber: nil
        )

        XCTAssertEqual(loaded, expected)
        XCTAssertNil(store.saved)
        XCTAssertTrue(legacy.wasCleared)
    }
}

private final class FakeCharacterPreferencesStore: CharacterPreferencesStoring {
    private let loaded: CharacterPreferences
    private let saveSucceeds: Bool
    private(set) var saved: CharacterPreferences?

    init(
        loaded: CharacterPreferences = CharacterPreferences(),
        saveSucceeds: Bool
    ) {
        self.loaded = loaded
        self.saveSucceeds = saveSucceeds
    }

    func load() -> CharacterPreferences { loaded }

    func save(_ preferences: CharacterPreferences) -> Bool {
        saved = preferences
        return saveSucceeds
    }
}

private final class FakeLegacyCharacterPosition: CharacterLegacyPositionStoring {
    let origin: NSPoint?
    private(set) var wasCleared = false

    init(origin: NSPoint?) {
        self.origin = origin
    }

    func loadOrigin() -> NSPoint? { origin }
    func clearOrigin() { wasCleared = true }
}
