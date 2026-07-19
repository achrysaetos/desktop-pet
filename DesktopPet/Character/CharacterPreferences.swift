import AppKit
import Foundation

struct CharacterNormalizedPosition: Codable, Equatable, Sendable {
    let x: Double
    let y: Double

    init?(x: Double, y: Double) {
        guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else {
            return nil
        }
        self.x = x
        self.y = y
    }

    private enum CodingKeys: String, CodingKey {
        case x
        case y
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let x = try container.decode(Double.self, forKey: .x)
        let y = try container.decode(Double.self, forKey: .y)
        guard let value = CharacterNormalizedPosition(x: x, y: y) else {
            throw DecodingError.dataCorruptedError(
                forKey: .x,
                in: container,
                debugDescription: "Position must be finite and normalized."
            )
        }
        self = value
    }
}

struct CharacterTemperament: Codable, Equatable, Sendable {
    let vitality: Double
    let curiosity: Double
    let sociability: Double
    let expressiveness: Double
    let seed: UInt64

    init(
        vitality: Double,
        curiosity: Double,
        sociability: Double,
        expressiveness: Double,
        seed: UInt64
    ) {
        self.vitality = vitality
        self.curiosity = curiosity
        self.sociability = sociability
        self.expressiveness = expressiveness
        self.seed = seed
    }

    private enum CodingKeys: String, CodingKey {
        case vitality
        case curiosity
        case sociability
        case expressiveness
        case seed
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let vitality = try container.decode(Double.self, forKey: .vitality)
        let curiosity = try container.decode(Double.self, forKey: .curiosity)
        let sociability = try container.decode(Double.self, forKey: .sociability)
        let expressiveness = try container.decode(Double.self, forKey: .expressiveness)
        guard Self.areValid(
            vitality: vitality,
            curiosity: curiosity,
            sociability: sociability,
            expressiveness: expressiveness
        ) else {
            throw DecodingError.dataCorruptedError(
                forKey: .vitality,
                in: container,
                debugDescription: "Temperament traits must be finite and between zero and one."
            )
        }
        self.init(
            vitality: vitality,
            curiosity: curiosity,
            sociability: sociability,
            expressiveness: expressiveness,
            seed: try container.decode(UInt64.self, forKey: .seed)
        )
    }

    var isValid: Bool {
        Self.areValid(
            vitality: vitality,
            curiosity: curiosity,
            sociability: sociability,
            expressiveness: expressiveness
        )
    }

    static func makeGenerated() -> CharacterTemperament {
        SystemCharacterTemperamentGenerator().makeTemperament()
    }

    private static func areValid(
        vitality: Double,
        curiosity: Double,
        sociability: Double,
        expressiveness: Double
    ) -> Bool {
        [vitality, curiosity, sociability, expressiveness].allSatisfy {
            $0.isFinite && (0...1).contains($0)
        }
    }
}

protocol CharacterTemperamentGenerating: Sendable {
    func makeTemperament() -> CharacterTemperament
}

private struct SystemCharacterTemperamentGenerator: CharacterTemperamentGenerating {
    func makeTemperament() -> CharacterTemperament {
        var generator = SystemRandomNumberGenerator()
        return CharacterTemperament(
            vitality: Double.random(in: 0.35...0.65, using: &generator),
            curiosity: Double.random(in: 0.35...0.65, using: &generator),
            sociability: Double.random(in: 0.35...0.65, using: &generator),
            expressiveness: Double.random(in: 0.35...0.65, using: &generator),
            seed: generator.next()
        )
    }
}

struct CharacterPreferences: Codable, Equatable, Sendable {
    static let version = 2

    var position: CharacterNormalizedPosition?
    var screenNumber: UInt32?
    var avatar: CharacterAvatar
    var scale: CharacterScale
    var clickThrough: Bool
    var pausedAnimations: Bool
    var forceReducedMotion: Bool
    var lastCelebrationTime: Date?
    var nextDance: CharacterDance
    var temperament: CharacterTemperament

    init(
        position: CharacterNormalizedPosition? = nil,
        screenNumber: UInt32? = nil,
        avatar: CharacterAvatar = .female,
        scale: CharacterScale = .medium,
        clickThrough: Bool = false,
        pausedAnimations: Bool = false,
        forceReducedMotion: Bool = false,
        lastCelebrationTime: Date? = nil,
        nextDance: CharacterDance = .arms,
        temperament: CharacterTemperament = CharacterTemperament.makeGenerated()
    ) {
        self.position = position
        self.screenNumber = screenNumber
        self.avatar = avatar
        self.scale = scale
        self.clickThrough = clickThrough
        self.pausedAnimations = pausedAnimations
        self.forceReducedMotion = forceReducedMotion
        self.lastCelebrationTime = lastCelebrationTime
        self.nextDance = nextDance
        self.temperament = temperament
    }

    private enum CodingKeys: String, CodingKey {
        case version
        case position
        case screenNumber
        case avatar
        case scale
        case clickThrough
        case pausedAnimations
        case forceReducedMotion
        case lastCelebrationTime
        case nextDance
        case temperament
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(Int.self, forKey: .version) == Self.version else {
            throw DecodingError.dataCorruptedError(
                forKey: .version,
                in: container,
                debugDescription: "Unsupported character preferences version."
            )
        }
        position = try container.decodeIfPresent(CharacterNormalizedPosition.self, forKey: .position)
        screenNumber = try container.decodeIfPresent(UInt32.self, forKey: .screenNumber)
        avatar = try container.decode(CharacterAvatar.self, forKey: .avatar)
        scale = try container.decode(CharacterScale.self, forKey: .scale)
        clickThrough = try container.decode(Bool.self, forKey: .clickThrough)
        pausedAnimations = try container.decode(Bool.self, forKey: .pausedAnimations)
        forceReducedMotion = try container.decode(Bool.self, forKey: .forceReducedMotion)
        lastCelebrationTime = try container.decodeIfPresent(Date.self, forKey: .lastCelebrationTime)
        nextDance = try container.decode(CharacterDance.self, forKey: .nextDance)
        temperament = try container.decode(CharacterTemperament.self, forKey: .temperament)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.version, forKey: .version)
        try container.encode(position, forKey: .position)
        try container.encode(screenNumber, forKey: .screenNumber)
        try container.encode(avatar, forKey: .avatar)
        try container.encode(scale, forKey: .scale)
        try container.encode(clickThrough, forKey: .clickThrough)
        try container.encode(pausedAnimations, forKey: .pausedAnimations)
        try container.encode(forceReducedMotion, forKey: .forceReducedMotion)
        try container.encode(lastCelebrationTime, forKey: .lastCelebrationTime)
        try container.encode(nextDance, forKey: .nextDance)
        try container.encode(temperament, forKey: .temperament)
    }

    var celebrationState: CharacterCelebrationState {
        CharacterCelebrationState(
            lastCelebrationTime: lastCelebrationTime,
            nextDance: nextDance
        )
    }

    mutating func apply(_ state: CharacterCelebrationState) {
        lastCelebrationTime = state.lastCelebrationTime
        nextDance = state.nextDance
    }

    @discardableResult
    mutating func resetLaunchControls() -> Bool {
        guard clickThrough || pausedAnimations || forceReducedMotion else { return false }
        clickThrough = false
        pausedAnimations = false
        forceReducedMotion = false
        return true
    }
}

protocol CharacterPreferencesStoring: AnyObject {
    func load() -> CharacterPreferences
    @discardableResult func save(_ preferences: CharacterPreferences) -> Bool
}

final class UserDefaultsCharacterPreferencesStore: CharacterPreferencesStoring {
    static let key = "pet.character.preferences.v1"

    private let defaults: UserDefaults
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let temperamentGenerator: any CharacterTemperamentGenerating
    private var volatileRecovery: CharacterPreferences?

    init(
        defaults: UserDefaults = .standard,
        temperamentGenerator: any CharacterTemperamentGenerating = SystemCharacterTemperamentGenerator()
    ) {
        self.defaults = defaults
        self.temperamentGenerator = temperamentGenerator
        encoder = JSONEncoder()
        decoder = JSONDecoder()
    }

    func load() -> CharacterPreferences {
        if let volatileRecovery {
            return volatileRecovery
        }
        guard let data = defaults.data(forKey: Self.key) else {
            return makeAndPersistDefaultPreferences()
        }
        guard let version = try? decoder.decode(VersionedPreferences.self, from: data).version else {
            return makeAndPersistDefaultPreferences()
        }
        switch version {
        case CharacterPreferences.version:
            return (try? decoder.decode(CharacterPreferences.self, from: data))
                ?? makeAndPersistDefaultPreferences()
        case 1:
            return migrateV1(data) ?? makeAndPersistDefaultPreferences()
        default:
            return makeAndPersistDefaultPreferences()
        }
    }

    @discardableResult
    func save(_ preferences: CharacterPreferences) -> Bool {
        guard preferences.temperament.isValid, let data = try? encoder.encode(preferences) else {
            return false
        }
        defaults.set(data, forKey: Self.key)
        let didSave = defaults.data(forKey: Self.key) == data
        if didSave {
            volatileRecovery = nil
        }
        return didSave
    }

    private func migrateV1(_ data: Data) -> CharacterPreferences? {
        guard let v1 = try? decoder.decode(CharacterPreferencesV1.self, from: data) else {
            return nil
        }
        let preferences = CharacterPreferences(
            position: v1.position,
            screenNumber: v1.screenNumber,
            avatar: v1.avatar,
            scale: v1.scale,
            clickThrough: v1.clickThrough,
            pausedAnimations: v1.pausedAnimations,
            forceReducedMotion: v1.forceReducedMotion,
            lastCelebrationTime: v1.lastCelebrationTime,
            nextDance: v1.nextDance,
            temperament: makeValidTemperament()
        )
        return persistRecovered(preferences)
    }

    private func makeAndPersistDefaultPreferences() -> CharacterPreferences {
        persistRecovered(CharacterPreferences(temperament: makeValidTemperament()))
    }

    private func makeValidTemperament() -> CharacterTemperament {
        let temperament = temperamentGenerator.makeTemperament()
        return temperament.isValid ? temperament : CharacterTemperament.makeGenerated()
    }

    private func persistRecovered(_ preferences: CharacterPreferences) -> CharacterPreferences {
        if !save(preferences) {
            volatileRecovery = preferences
        }
        return preferences
    }
}

private struct VersionedPreferences: Decodable {
    let version: Int
}

private struct CharacterPreferencesV1: Decodable {
    let position: CharacterNormalizedPosition?
    let screenNumber: UInt32?
    let avatar: CharacterAvatar
    let scale: CharacterScale
    let clickThrough: Bool
    let pausedAnimations: Bool
    let forceReducedMotion: Bool
    let lastCelebrationTime: Date?
    let nextDance: CharacterDance

    private enum CodingKeys: String, CodingKey {
        case version
        case position
        case screenNumber
        case avatar
        case scale
        case clickThrough
        case pausedAnimations
        case forceReducedMotion
        case lastCelebrationTime
        case nextDance
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(Int.self, forKey: .version) == 1 else {
            throw DecodingError.dataCorruptedError(
                forKey: .version,
                in: container,
                debugDescription: "Expected version-one character preferences."
            )
        }
        position = try container.decodeIfPresent(CharacterNormalizedPosition.self, forKey: .position)
        screenNumber = try container.decodeIfPresent(UInt32.self, forKey: .screenNumber)
        avatar = try container.decode(CharacterAvatar.self, forKey: .avatar)
        scale = try container.decode(CharacterScale.self, forKey: .scale)
        clickThrough = try container.decode(Bool.self, forKey: .clickThrough)
        pausedAnimations = try container.decode(Bool.self, forKey: .pausedAnimations)
        forceReducedMotion = try container.decode(Bool.self, forKey: .forceReducedMotion)
        lastCelebrationTime = try container.decodeIfPresent(Date.self, forKey: .lastCelebrationTime)
        nextDance = try container.decode(CharacterDance.self, forKey: .nextDance)
    }
}

protocol CharacterLegacyPositionStoring: AnyObject {
    func loadOrigin() -> NSPoint?
    func clearOrigin()
}

final class UserDefaultsCharacterLegacyPositionStore: CharacterLegacyPositionStoring {
    private enum Key {
        static let x = "pet.windowX"
        static let y = "pet.windowY"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func loadOrigin() -> NSPoint? {
        guard
            let x = defaults.object(forKey: Key.x) as? Double,
            let y = defaults.object(forKey: Key.y) as? Double,
            x.isFinite,
            y.isFinite
        else { return nil }
        return NSPoint(x: x, y: y)
    }

    func clearOrigin() {
        defaults.removeObject(forKey: Key.x)
        defaults.removeObject(forKey: Key.y)
    }
}
