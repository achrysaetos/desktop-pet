import XCTest
@testable import DesktopPet

final class PetPreferencesTests: XCTestCase {
    func testUserDefaultsStorePersistsFolderAndThreadAsOnePreferenceSnapshot() throws {
        let suiteName = "DesktopPetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsPetPreferencesStore(defaults: defaults)
        XCTAssertTrue(store.load().isCollapsed)
        let expected = PetPreferences(
            selectedFolderPath: "/tmp/project",
            threadID: "thread-1",
            isCollapsed: true
        )

        store.save(expected)

        XCTAssertEqual(store.load(), expected)
    }

    func testLatestReplyPersistenceDefaultsOnAndRoundTripsOff() throws {
        let suiteName = "DesktopPetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsPetPreferencesStore(defaults: defaults)

        XCTAssertTrue(store.load().keepsLatestReplyVisible)
        var preferences = store.load()
        preferences.keepsLatestReplyVisible = false
        store.save(preferences)
        XCTAssertFalse(store.load().keepsLatestReplyVisible)
    }
}
