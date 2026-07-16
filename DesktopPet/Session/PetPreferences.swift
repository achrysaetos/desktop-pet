import Foundation

struct PetPreferences: Codable, Equatable, Sendable {
    var selectedFolderPath: String?
    var threadID: String?
    var windowX: Double?
    var windowY: Double?
    var isCollapsed: Bool

    init(
        selectedFolderPath: String? = nil,
        threadID: String? = nil,
        windowX: Double? = nil,
        windowY: Double? = nil,
        isCollapsed: Bool = false
    ) {
        self.selectedFolderPath = selectedFolderPath
        self.threadID = threadID
        self.windowX = windowX
        self.windowY = windowY
        self.isCollapsed = isCollapsed
    }
}

protocol PetPreferencesStoring: Sendable {
    func load() -> PetPreferences
    func save(_ preferences: PetPreferences)
}

final class UserDefaultsPetPreferencesStore: PetPreferencesStoring, @unchecked Sendable {
    private enum Key {
        static let selectedFolderPath = "pet.selectedFolderPath"
        static let threadID = "pet.threadID"
        static let windowX = "pet.windowX"
        static let windowY = "pet.windowY"
        static let collapsed = "pet.isCollapsed"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> PetPreferences {
        PetPreferences(
            selectedFolderPath: defaults.string(forKey: Key.selectedFolderPath),
            threadID: defaults.string(forKey: Key.threadID),
            windowX: defaults.object(forKey: Key.windowX) as? Double,
            windowY: defaults.object(forKey: Key.windowY) as? Double,
            isCollapsed: defaults.bool(forKey: Key.collapsed)
        )
    }

    func save(_ preferences: PetPreferences) {
        set(preferences.selectedFolderPath, forKey: Key.selectedFolderPath)
        set(preferences.threadID, forKey: Key.threadID)
        set(preferences.windowX, forKey: Key.windowX)
        set(preferences.windowY, forKey: Key.windowY)
        defaults.set(preferences.isCollapsed, forKey: Key.collapsed)
    }

    private func set(_ value: Any?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
