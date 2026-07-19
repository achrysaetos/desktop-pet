import AppKit
import XCTest
@testable import DesktopPet

final class CharacterPreferencesTests: XCTestCase {
    func testFreshStoreGeneratesAndPersistsTemperamentOnce() throws {
        let suite = "CharacterPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let generator = FakeCharacterTemperamentGenerator(temperament: deterministicTemperament)
        let store = UserDefaultsCharacterPreferencesStore(
            defaults: defaults,
            temperamentGenerator: generator
        )

        let first = store.load()
        let second = store.load()

        XCTAssertEqual(first, second)
        XCTAssertEqual(first.temperament, deterministicTemperament)
        XCTAssertEqual(generator.callCount, 1)
        let stored = try XCTUnwrap(defaults.data(forKey: UserDefaultsCharacterPreferencesStore.key))
        XCTAssertEqual(try JSONDecoder().decode(CharacterPreferences.self, from: stored), first)
    }

    func testFailedFreshRecoverySaveReusesOneBoundedInMemoryValue() throws {
        let suite = "CharacterPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(RejectingCharacterUserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let generator = FakeCharacterTemperamentGenerator(temperament: deterministicTemperament)
        let store = UserDefaultsCharacterPreferencesStore(
            defaults: defaults,
            temperamentGenerator: generator
        )

        let first = store.load()
        let second = store.load()

        XCTAssertEqual(first, second)
        XCTAssertEqual(first.temperament, deterministicTemperament)
        XCTAssertEqual(generator.callCount, 1)
        XCTAssertNil(defaults.data(forKey: UserDefaultsCharacterPreferencesStore.key))
    }

    func testDefaultsAndAllValuesPersistInOneVersionedJSONPreference() throws {
        let suite = "CharacterPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsCharacterPreferencesStore(defaults: defaults)
        let loadedDefaults = store.load()
        XCTAssertNil(loadedDefaults.position)
        XCTAssertNil(loadedDefaults.screenNumber)
        XCTAssertEqual(loadedDefaults.avatar, .female)
        XCTAssertEqual(loadedDefaults.scale, .medium)
        XCTAssertFalse(loadedDefaults.clickThrough)
        XCTAssertFalse(loadedDefaults.pausedAnimations)
        XCTAssertFalse(loadedDefaults.forceReducedMotion)
        XCTAssertNil(loadedDefaults.lastCelebrationTime)
        XCTAssertEqual(loadedDefaults.nextDance, .arms)
        assertGeneratedTemperamentIsBounded(loadedDefaults.temperament)

        let expected = CharacterPreferences(
            position: CharacterNormalizedPosition(x: 0.25, y: 0.75),
            screenNumber: 7,
            avatar: .male,
            scale: .large,
            clickThrough: true,
            pausedAnimations: true,
            forceReducedMotion: true,
            lastCelebrationTime: Date(timeIntervalSince1970: 1234),
            nextDance: .snake,
            temperament: deterministicTemperament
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
            nextDance: .snake,
            temperament: deterministicTemperament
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
        XCTAssertEqual(preferences.temperament, deterministicTemperament)
        XCTAssertFalse(preferences.resetLaunchControls())
    }

    func testV1MigrationPreservesEveryPreferenceAndWritesV2ToTheSameKey() throws {
        let suite = "CharacterPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(v1Fixture, forKey: UserDefaultsCharacterPreferencesStore.key)
        let generator = FakeCharacterTemperamentGenerator(temperament: deterministicTemperament)
        let store = UserDefaultsCharacterPreferencesStore(
            defaults: defaults,
            temperamentGenerator: generator
        )

        let loaded = store.load()

        XCTAssertEqual(loaded.position, CharacterNormalizedPosition(x: 0.25, y: 0.75))
        XCTAssertEqual(loaded.screenNumber, 7)
        XCTAssertEqual(loaded.avatar, .male)
        XCTAssertEqual(loaded.scale, .large)
        XCTAssertTrue(loaded.clickThrough)
        XCTAssertTrue(loaded.pausedAnimations)
        XCTAssertTrue(loaded.forceReducedMotion)
        XCTAssertEqual(loaded.lastCelebrationTime, Date(timeIntervalSinceReferenceDate: 1234))
        XCTAssertEqual(loaded.nextDance, .snake)
        XCTAssertEqual(loaded.temperament, deterministicTemperament)
        XCTAssertEqual(generator.callCount, 1)

        let stored = try XCTUnwrap(defaults.data(forKey: UserDefaultsCharacterPreferencesStore.key))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: stored) as? [String: Any])
        XCTAssertEqual(object["version"] as? Int, 2)
        XCTAssertEqual(try JSONDecoder().decode(CharacterPreferences.self, from: stored), loaded)
    }

    func testV2RoundTripDoesNotRegenerateTemperament() throws {
        let suite = "CharacterPreferencesTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let generator = FakeCharacterTemperamentGenerator(temperament: deterministicTemperament)
        let store = UserDefaultsCharacterPreferencesStore(
            defaults: defaults,
            temperamentGenerator: generator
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
            nextDance: .snake,
            temperament: deterministicTemperament
        )

        XCTAssertTrue(store.save(expected))
        XCTAssertEqual(store.load(), expected)
        XCTAssertEqual(generator.callCount, 0)
    }

    func testMalformedV2TemperamentRecoversInsteadOfAcceptingInvalidTraits() throws {
        for trait in ["NaN", "Infinity", "-Infinity", "1.01", "-0.01"] {
            let suite = "CharacterPreferencesTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let malformed = """
            {"version":2,"position":null,"screenNumber":null,"avatar":"male","scale":"large","clickThrough":true,"pausedAnimations":true,"forceReducedMotion":true,"lastCelebrationTime":1234,"nextDance":"snake","temperament":{"vitality":\(trait),"curiosity":0.47,"sociability":0.53,"expressiveness":0.59,"seed":7}}
            """.data(using: .utf8)!
            defaults.set(malformed, forKey: UserDefaultsCharacterPreferencesStore.key)
            let generator = FakeCharacterTemperamentGenerator(temperament: deterministicTemperament)
            let store = UserDefaultsCharacterPreferencesStore(
                defaults: defaults,
                temperamentGenerator: generator
            )

            let loaded = store.load()
            let repeated = store.load()

            XCTAssertEqual(loaded.temperament, deterministicTemperament, "trait=\(trait)")
            XCTAssertEqual(repeated, loaded, "trait=\(trait)")
            XCTAssertEqual(generator.callCount, 1, "trait=\(trait)")
            let stored = try XCTUnwrap(
                defaults.data(forKey: UserDefaultsCharacterPreferencesStore.key),
                "trait=\(trait)"
            )
            XCTAssertEqual(
                try JSONDecoder().decode(CharacterPreferences.self, from: stored),
                loaded,
                "trait=\(trait)"
            )
        }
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

    func testResetAndCompactSettingsPlacementUseSharedConversationAnchor() {
        let visible = NSRect(x: 0, y: 0, width: 1600, height: 1000)
        XCTAssertEqual(
            CharacterPlacement.resetOrigin(
                size: CharacterScale.medium.windowSize,
                in: visible
            ),
            NSPoint(x: 1356, y: 600)
        )

        let character = NSRect(x: 100, y: 500, width: 220, height: 352)
        let placement = CharacterPlacement.conversationPlacement(
            surfaceSize: NSSize(width: 300, height: 188),
            characterFrame: character,
            visibleFrame: visible
        )

        XCTAssertEqual(placement.side, .above)
        XCTAssertEqual(placement.frame.size, NSSize(width: 300, height: 188))
        XCTAssertEqual(placement.frame.midX, character.midX)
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
            screenNumber: 4,
            temperament: deterministicTemperament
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

    func testMigrationOfAlreadyLoadedPreferencesDoesNotReadStoreAgain() {
        let store = FakeCharacterPreferencesStore(
            loaded: CharacterPreferences(temperament: deterministicTemperament),
            saveSucceeds: true
        )
        let loaded = store.load()

        let migrated = CharacterPreferencesMigration.migrateLoaded(
            loaded,
            store: store,
            legacy: FakeLegacyCharacterPosition(origin: nil),
            characterSize: CharacterScale.medium.windowSize,
            screens: [],
            mainScreenNumber: nil
        )

        XCTAssertEqual(migrated, loaded)
        XCTAssertEqual(store.loadCount, 1)
    }
}

private let deterministicTemperament = CharacterTemperament(
    vitality: 0.41,
    curiosity: 0.47,
    sociability: 0.53,
    expressiveness: 0.59,
    seed: 7
)

private let v1Fixture = """
{"version":1,"position":{"x":0.25,"y":0.75},"screenNumber":7,"avatar":"male","scale":"large","clickThrough":true,"pausedAnimations":true,"forceReducedMotion":true,"lastCelebrationTime":1234,"nextDance":"snake"}
""".data(using: .utf8)!

private func assertGeneratedTemperamentIsBounded(_ temperament: CharacterTemperament) {
    for trait in [
        temperament.vitality,
        temperament.curiosity,
        temperament.sociability,
        temperament.expressiveness,
    ] {
        XCTAssertTrue((0.35...0.65).contains(trait))
    }
}

private final class FakeCharacterTemperamentGenerator: CharacterTemperamentGenerating, @unchecked Sendable {
    private let temperament: CharacterTemperament
    private(set) var callCount = 0

    init(temperament: CharacterTemperament) {
        self.temperament = temperament
    }

    func makeTemperament() -> CharacterTemperament {
        callCount += 1
        return temperament
    }
}

private final class RejectingCharacterUserDefaults: UserDefaults, @unchecked Sendable {
    override func set(_ value: Any?, forKey defaultName: String) {
        guard defaultName != UserDefaultsCharacterPreferencesStore.key else { return }
        super.set(value, forKey: defaultName)
    }
}

private final class FakeCharacterPreferencesStore: CharacterPreferencesStoring {
    private let loaded: CharacterPreferences
    private let saveSucceeds: Bool
    private(set) var saved: CharacterPreferences?
    private(set) var loadCount = 0

    init(
        loaded: CharacterPreferences = CharacterPreferences(),
        saveSucceeds: Bool
    ) {
        self.loaded = loaded
        self.saveSucceeds = saveSucceeds
    }

    func load() -> CharacterPreferences {
        loadCount += 1
        return loaded
    }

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
