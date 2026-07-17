import Combine
import Foundation

struct PetPreferences: Codable, Equatable, Sendable {
    var selectedFolderPath: String?
    var threadID: String?
    var characterOriginX: Double?
    var characterOriginY: Double?
    var controlsHidden: Bool
    var avatar: CharacterAvatar
    var characterSize: CharacterSize
    var showsResponsePreviews: Bool
    var showsNonActionableBubbles: Bool

    init(
        selectedFolderPath: String? = nil,
        threadID: String? = nil,
        characterOriginX: Double? = nil,
        characterOriginY: Double? = nil,
        controlsHidden: Bool = false,
        avatar: CharacterAvatar = .female,
        characterSize: CharacterSize = .medium,
        showsResponsePreviews: Bool = true,
        showsNonActionableBubbles: Bool = true
    ) {
        self.selectedFolderPath = selectedFolderPath
        self.threadID = threadID
        self.characterOriginX = characterOriginX
        self.characterOriginY = characterOriginY
        self.controlsHidden = controlsHidden
        self.avatar = avatar
        self.characterSize = characterSize
        self.showsResponsePreviews = showsResponsePreviews
        self.showsNonActionableBubbles = showsNonActionableBubbles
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
        static let characterOriginX = "pet.characterOriginX"
        static let characterOriginY = "pet.characterOriginY"
        static let controlsHidden = "pet.controlsHidden"
        static let avatar = "pet.avatar"
        static let characterSize = "pet.characterSize"
        static let showsResponsePreviews = "pet.showsResponsePreviews"
        static let showsNonActionableBubbles = "pet.showsNonActionableBubbles"

        static let legacyWindowX = "pet.windowX"
        static let legacyWindowY = "pet.windowY"
        static let legacyCollapsed = "pet.isCollapsed"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() -> PetPreferences {
        PetPreferences(
            selectedFolderPath: defaults.string(forKey: Key.selectedFolderPath),
            threadID: defaults.string(forKey: Key.threadID),
            characterOriginX: double(
                forKey: Key.characterOriginX,
                legacyKey: Key.legacyWindowX
            ),
            characterOriginY: double(
                forKey: Key.characterOriginY,
                legacyKey: Key.legacyWindowY
            ),
            controlsHidden: bool(
                forKey: Key.controlsHidden,
                legacyKey: Key.legacyCollapsed,
                default: false
            ),
            avatar: defaults.string(forKey: Key.avatar)
                .flatMap(CharacterAvatar.init(rawValue:)) ?? .female,
            characterSize: defaults.string(forKey: Key.characterSize)
                .flatMap(CharacterSize.init(rawValue:)) ?? .medium,
            showsResponsePreviews: bool(
                forKey: Key.showsResponsePreviews,
                default: true
            ),
            showsNonActionableBubbles: bool(
                forKey: Key.showsNonActionableBubbles,
                default: true
            )
        )
    }

    func save(_ preferences: PetPreferences) {
        set(preferences.selectedFolderPath, forKey: Key.selectedFolderPath)
        set(preferences.threadID, forKey: Key.threadID)
        set(preferences.characterOriginX, forKey: Key.characterOriginX)
        set(preferences.characterOriginY, forKey: Key.characterOriginY)
        defaults.set(preferences.controlsHidden, forKey: Key.controlsHidden)
        defaults.set(preferences.avatar.rawValue, forKey: Key.avatar)
        defaults.set(preferences.characterSize.rawValue, forKey: Key.characterSize)
        defaults.set(preferences.showsResponsePreviews, forKey: Key.showsResponsePreviews)
        defaults.set(
            preferences.showsNonActionableBubbles,
            forKey: Key.showsNonActionableBubbles
        )
        defaults.removeObject(forKey: Key.legacyWindowX)
        defaults.removeObject(forKey: Key.legacyWindowY)
        defaults.removeObject(forKey: Key.legacyCollapsed)
    }

    private func double(forKey key: String, legacyKey: String) -> Double? {
        (defaults.object(forKey: key) ?? defaults.object(forKey: legacyKey)) as? Double
    }

    private func bool(forKey key: String, legacyKey: String? = nil, default value: Bool) -> Bool {
        if let stored = defaults.object(forKey: key) as? Bool { return stored }
        if let legacyKey, let stored = defaults.object(forKey: legacyKey) as? Bool {
            return stored
        }
        return value
    }

    private func set(_ value: Any?, forKey key: String) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

@MainActor
final class PetPreferencesController: ObservableObject {
    @Published private(set) var preferences: PetPreferences
    @Published private(set) var quietModeUntil: Date?
    @Published private(set) var isClickThrough = false
    @Published private(set) var clickThroughUntil: Date?
    @Published private(set) var prefersReducedMotion = false

    private let store: any PetPreferencesStoring

    init(store: any PetPreferencesStoring = UserDefaultsPetPreferencesStore()) {
        self.store = store
        preferences = store.load()
    }

    func update(_ mutation: (inout PetPreferences) -> Void) {
        var updated = preferences
        mutation(&updated)
        guard updated != preferences else { return }
        preferences = updated
        store.save(updated)
    }

    func enableQuietMode(now: Date = Date(), duration: TimeInterval = 60 * 60) {
        quietModeUntil = now.addingTimeInterval(max(0, duration))
    }

    func disableQuietMode() {
        quietModeUntil = nil
    }

    func isQuietModeActive(at date: Date = Date()) -> Bool {
        quietModeUntil.map { date < $0 } ?? false
    }

    func setClickThrough(_ enabled: Bool, now: Date = Date()) {
        isClickThrough = enabled
        clickThroughUntil = enabled
            ? CharacterClickThroughPolicy.deadline(startingAt: now)
            : nil
    }

    func setReduceMotion(_ enabled: Bool) {
        prefersReducedMotion = enabled
    }

    func refreshEphemeralState(at date: Date = Date()) {
        if let quietModeUntil, date >= quietModeUntil {
            self.quietModeUntil = nil
        }
        if !CharacterClickThroughPolicy.isActive(until: clickThroughUntil, at: date) {
            clickThroughUntil = nil
            isClickThrough = false
        }
    }
}
