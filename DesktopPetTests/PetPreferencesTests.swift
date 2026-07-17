import XCTest
@testable import DesktopPet

@MainActor
final class PetPreferencesTests: XCTestCase {
    func testUserDefaultsStorePersistsCompanionPreferenceSnapshot() throws {
        let suiteName = "DesktopPetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsPetPreferencesStore(defaults: defaults)
        let expected = PetPreferences(
            selectedFolderPath: "/tmp/project",
            threadID: "thread-1",
            characterOriginX: 12,
            characterOriginY: 34,
            controlsHidden: true,
            avatar: .male,
            characterSize: .large,
            showsResponsePreviews: false,
            showsNonActionableBubbles: false
        )

        store.save(expected)

        XCTAssertEqual(store.load(), expected)
    }

    func testUserDefaultsStoreMigratesLegacyWindowAndCollapsedKeys() throws {
        let suiteName = "DesktopPetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(45.0, forKey: "pet.windowX")
        defaults.set(67.0, forKey: "pet.windowY")
        defaults.set(true, forKey: "pet.isCollapsed")
        let store = UserDefaultsPetPreferencesStore(defaults: defaults)

        let migrated = store.load()

        XCTAssertEqual(migrated.characterOriginX, 45)
        XCTAssertEqual(migrated.characterOriginY, 67)
        XCTAssertTrue(migrated.controlsHidden)
        XCTAssertEqual(migrated.avatar, .female)
        XCTAssertEqual(migrated.characterSize, .medium)
        XCTAssertTrue(migrated.showsResponsePreviews)
        XCTAssertTrue(migrated.showsNonActionableBubbles)

        store.save(migrated)

        XCTAssertEqual(defaults.object(forKey: "pet.characterOriginX") as? Double, 45)
        XCTAssertEqual(defaults.object(forKey: "pet.characterOriginY") as? Double, 67)
        XCTAssertEqual(defaults.object(forKey: "pet.controlsHidden") as? Bool, true)
        XCTAssertNil(defaults.object(forKey: "pet.windowX"))
        XCTAssertNil(defaults.object(forKey: "pet.windowY"))
        XCTAssertNil(defaults.object(forKey: "pet.isCollapsed"))
    }

    func testNewVisibilityKeyTakesPrecedenceOverLegacyCollapsedKey() throws {
        let suiteName = "DesktopPetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(false, forKey: "pet.controlsHidden")
        defaults.set(true, forKey: "pet.isCollapsed")

        let loaded = UserDefaultsPetPreferencesStore(defaults: defaults).load()

        XCTAssertFalse(loaded.controlsHidden)
    }

    func testControllerPersistsMutationsButKeepsEphemeralCompanionStateInMemory() throws {
        let suiteName = "DesktopPetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsPetPreferencesStore(defaults: defaults)
        let controller = PetPreferencesController(store: store)
        let now = Date(timeIntervalSince1970: 1_000)

        controller.update { preferences in
            preferences.avatar = .male
            preferences.controlsHidden = true
        }
        controller.enableQuietMode(now: now)
        controller.setClickThrough(true, now: now)
        controller.setReduceMotion(true)

        XCTAssertEqual(store.load().avatar, .male)
        XCTAssertTrue(store.load().controlsHidden)
        XCTAssertEqual(controller.quietModeUntil, now.addingTimeInterval(60 * 60))
        XCTAssertTrue(controller.isQuietModeActive(at: now.addingTimeInterval(59 * 60)))
        XCTAssertFalse(controller.isQuietModeActive(at: now.addingTimeInterval(61 * 60)))
        XCTAssertTrue(controller.isClickThrough)
        XCTAssertEqual(
            controller.clickThroughUntil,
            CharacterClickThroughPolicy.deadline(startingAt: now)
        )
        XCTAssertTrue(controller.prefersReducedMotion)

        controller.refreshEphemeralState(at: now.addingTimeInterval(10 * 60))
        XCTAssertFalse(controller.isClickThrough)
        XCTAssertNil(controller.clickThroughUntil)

        let relaunched = PetPreferencesController(store: store)
        XCTAssertNil(relaunched.quietModeUntil)
        XCTAssertFalse(relaunched.isClickThrough)
        XCTAssertNil(relaunched.clickThroughUntil)
        XCTAssertFalse(relaunched.prefersReducedMotion)
        XCTAssertEqual(relaunched.preferences.avatar, .male)
        XCTAssertTrue(relaunched.preferences.controlsHidden)
    }

    func testRenewedQuietAndClickThroughDeadlinesIgnoreOlderExpiry() throws {
        let suiteName = "DesktopPetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let controller = PetPreferencesController(
            store: UserDefaultsPetPreferencesStore(defaults: defaults)
        )
        let start = Date(timeIntervalSinceReferenceDate: 1_000)
        controller.enableQuietMode(now: start)
        controller.setClickThrough(true, now: start)

        let renewedAt = start.addingTimeInterval(5 * 60)
        controller.enableQuietMode(now: renewedAt)
        controller.setClickThrough(true, now: renewedAt)
        controller.refreshEphemeralState(
            at: CharacterClickThroughPolicy.deadline(startingAt: start)
        )

        XCTAssertTrue(controller.isQuietModeActive(at: renewedAt))
        XCTAssertTrue(controller.isClickThrough)
        XCTAssertEqual(
            controller.clickThroughUntil,
            CharacterClickThroughPolicy.deadline(startingAt: renewedAt)
        )
    }

}
