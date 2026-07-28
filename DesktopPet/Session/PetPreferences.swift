import Foundation

struct PetPreferences: Codable, Equatable, Sendable {
    var selectedFolderPath: String?
    var threadID: String?
    var isCollapsed: Bool
    var keepsLatestReplyVisible: Bool
    var voiceDisclosureID: String?

    init(
        selectedFolderPath: String? = nil,
        threadID: String? = nil,
        isCollapsed: Bool = true,
        keepsLatestReplyVisible: Bool = true,
        voiceDisclosureID: String? = nil
    ) {
        self.selectedFolderPath = selectedFolderPath
        self.threadID = threadID
        self.isCollapsed = isCollapsed
        self.keepsLatestReplyVisible = keepsLatestReplyVisible
        self.voiceDisclosureID = voiceDisclosureID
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
        static let collapsed = "pet.isCollapsed"
        static let keepsLatestReplyVisible = "pet.keepsLatestReplyVisible"
        static let voiceDisclosureID = "pet.voiceDisclosureID"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> PetPreferences {
        PetPreferences(
            selectedFolderPath: defaults.string(forKey: Key.selectedFolderPath),
            threadID: defaults.string(forKey: Key.threadID),
            isCollapsed: (defaults.object(forKey: Key.collapsed) as? Bool) ?? true,
            keepsLatestReplyVisible: (
                defaults.object(forKey: Key.keepsLatestReplyVisible) as? Bool
            ) ?? true,
            voiceDisclosureID: defaults.string(forKey: Key.voiceDisclosureID)
        )
    }

    func save(_ preferences: PetPreferences) {
        set(preferences.selectedFolderPath, forKey: Key.selectedFolderPath)
        set(preferences.threadID, forKey: Key.threadID)
        defaults.set(preferences.isCollapsed, forKey: Key.collapsed)
        defaults.set(
            preferences.keepsLatestReplyVisible,
            forKey: Key.keepsLatestReplyVisible
        )
        set(preferences.voiceDisclosureID, forKey: Key.voiceDisclosureID)
    }

    private func set(_ value: Any?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
