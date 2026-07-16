import XCTest
@testable import DesktopPet

final class PetPreferencesTests: XCTestCase {
    func testUserDefaultsStorePersistsFolderAndThreadAsOnePreferenceSnapshot() throws {
        let suiteName = "DesktopPetTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = UserDefaultsPetPreferencesStore(defaults: defaults)
        let expected = PetPreferences(
            selectedFolderPath: "/tmp/project",
            threadID: "thread-1",
            windowX: 12,
            windowY: 34,
            isCollapsed: true
        )

        store.save(expected)

        XCTAssertEqual(store.load(), expected)
    }
}
