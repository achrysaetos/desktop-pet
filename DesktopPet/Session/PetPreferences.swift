import Foundation

struct PetPreferences: Codable, Equatable, Sendable {
    var selectedFolderPath: String?
    var threadID: String?
    var keepsLatestReplyVisible: Bool

    init(
        selectedFolderPath: String? = nil,
        threadID: String? = nil,
        keepsLatestReplyVisible: Bool = true
    ) {
        self.selectedFolderPath = selectedFolderPath
        self.threadID = threadID
        self.keepsLatestReplyVisible = keepsLatestReplyVisible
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
        static let keepsLatestReplyVisible = "pet.keepsLatestReplyVisible"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> PetPreferences {
        PetPreferences(
            selectedFolderPath: defaults.string(forKey: Key.selectedFolderPath),
            threadID: defaults.string(forKey: Key.threadID),
            keepsLatestReplyVisible: (
                defaults.object(forKey: Key.keepsLatestReplyVisible) as? Bool
            ) ?? true
        )
    }

    func save(_ preferences: PetPreferences) {
        set(preferences.selectedFolderPath, forKey: Key.selectedFolderPath)
        set(preferences.threadID, forKey: Key.threadID)
        defaults.set(
            preferences.keepsLatestReplyVisible,
            forKey: Key.keepsLatestReplyVisible
        )
    }

    private func set(_ value: Any?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
