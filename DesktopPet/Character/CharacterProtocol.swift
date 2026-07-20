import CoreFoundation
import Foundation

enum CharacterProtocol {
    static let version = 3
    static let handlerName = "desktopPetCharacter"
}

struct CanonicalUInt64: Codable, Equatable, Sendable {
    let value: UInt64

    init(_ value: UInt64) {
        self.value = value
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let value = Self.parse(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Expected a canonical unsigned decimal string."
            )
        }
        self.value = value
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(String(value))
    }

    static func parse(_ value: String) -> UInt64? {
        guard !value.isEmpty else { return nil }
        if value == "0" { return 0 }
        guard value.first.map({ $0 >= "1" && $0 <= "9" }) == true else { return nil }
        guard value.dropFirst().allSatisfy({ $0 >= "0" && $0 <= "9" }) else { return nil }
        return UInt64(value)
    }
}

enum CharacterMode: String, Codable, CaseIterable, Equatable, Sendable {
    case offline
    case connecting
    case needsFolder
    case ready
    case working
    case needsApproval
    case needsInput
    case needsAttention
    case unknown
    case error
}

enum CharacterRenderPolicy: String, Codable, CaseIterable, Equatable, Sendable {
    case active
    case idle
    case suspended
}

enum CharacterAvatar: String, Codable, CaseIterable, Equatable, Sendable {
    case female
    case male
}

enum CharacterScale: String, Codable, CaseIterable, Equatable, Sendable {
    case small
    case medium
    case large
}

enum CharacterEventImportance: String, Codable, CaseIterable, Equatable, Sendable {
    case ambient
    case normal
    case attention
    case critical
}

enum CharacterTurnCompletion: String, Codable, CaseIterable, Equatable, Sendable {
    case external
    case standard
}

struct CharacterSnapshot: Codable, Equatable, Sendable {
    let protocolVersion: Int
    let revision: UInt64
    let contextEpoch: UInt64
    let mode: CharacterMode
    let isStreaming: Bool
    let hasActiveTool: Bool
    let reducedMotion: Bool
    let renderPolicy: CharacterRenderPolicy
    let avatar: CharacterAvatar
    let scale: CharacterScale
    let panelTarget: CharacterPanelTarget?
    let dancing: Bool

    init(
        revision: UInt64,
        contextEpoch: UInt64 = 0,
        mode: CharacterMode,
        isStreaming: Bool,
        hasActiveTool: Bool,
        reducedMotion: Bool,
        renderPolicy: CharacterRenderPolicy,
        avatar: CharacterAvatar,
        scale: CharacterScale,
        panelTarget: CharacterPanelTarget? = nil
    ) {
        protocolVersion = CharacterProtocol.version
        self.revision = revision
        self.contextEpoch = contextEpoch
        self.mode = mode
        self.isStreaming = isStreaming
        self.hasActiveTool = hasActiveTool
        self.reducedMotion = reducedMotion
        self.renderPolicy = renderPolicy
        self.avatar = avatar
        self.scale = scale
        self.panelTarget = panelTarget
        dancing = false
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case protocolVersion
        case revision
        case contextEpoch
        case mode
        case isStreaming
        case hasActiveTool
        case reducedMotion
        case renderPolicy
        case avatar
        case scale
        case panelTarget
        case dancing
    }

    init(from decoder: any Decoder) throws {
        try requireExactKeys(CodingKeys.allCases.map(\.rawValue), from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .protocolVersion)
        guard version == CharacterProtocol.version else {
            throw DecodingError.dataCorruptedError(
                forKey: .protocolVersion,
                in: container,
                debugDescription: "Unsupported protocol version."
            )
        }
        protocolVersion = version
        revision = try container.decode(CanonicalUInt64.self, forKey: .revision).value
        contextEpoch = try container.decode(CanonicalUInt64.self, forKey: .contextEpoch).value
        mode = try container.decode(CharacterMode.self, forKey: .mode)
        isStreaming = try container.decode(Bool.self, forKey: .isStreaming)
        hasActiveTool = try container.decode(Bool.self, forKey: .hasActiveTool)
        reducedMotion = try container.decode(Bool.self, forKey: .reducedMotion)
        renderPolicy = try container.decode(CharacterRenderPolicy.self, forKey: .renderPolicy)
        avatar = try container.decode(CharacterAvatar.self, forKey: .avatar)
        scale = try container.decode(CharacterScale.self, forKey: .scale)
        panelTarget = try container.decodeIfPresent(CharacterPanelTarget.self, forKey: .panelTarget)
        dancing = try container.decode(Bool.self, forKey: .dancing)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(protocolVersion, forKey: .protocolVersion)
        try container.encode(CanonicalUInt64(revision), forKey: .revision)
        try container.encode(CanonicalUInt64(contextEpoch), forKey: .contextEpoch)
        try container.encode(mode, forKey: .mode)
        try container.encode(isStreaming, forKey: .isStreaming)
        try container.encode(hasActiveTool, forKey: .hasActiveTool)
        try container.encode(reducedMotion, forKey: .reducedMotion)
        try container.encode(renderPolicy, forKey: .renderPolicy)
        try container.encode(avatar, forKey: .avatar)
        try container.encode(scale, forKey: .scale)
        try container.encode(panelTarget, forKey: .panelTarget)
        try container.encode(dancing, forKey: .dancing)
    }

    var propertyList: [String: Any] {
        [
            "protocolVersion": protocolVersion,
            "revision": String(revision),
            "contextEpoch": String(contextEpoch),
            "mode": mode.rawValue,
            "isStreaming": isStreaming,
            "hasActiveTool": hasActiveTool,
            "reducedMotion": reducedMotion,
            "renderPolicy": renderPolicy.rawValue,
            "avatar": avatar.rawValue,
            "scale": scale.rawValue,
            "panelTarget": panelTarget?.propertyList ?? NSNull(),
            "dancing": dancing,
        ]
    }
}

enum CharacterEventKind: Equatable, Sendable {
    case turnCompleted(CharacterTurnCompletion)
    case turnInterrupted
    case turnFailed
    case requestArrived
    case exceptionalSuccess
}

struct CharacterEvent: Codable, Equatable, Sendable {
    let protocolVersion: Int
    let sequence: UInt64
    let contextEpoch: UInt64
    let occurredAtMilliseconds: UInt64
    let importance: CharacterEventImportance
    let kind: CharacterEventKind

    init(
        sequence: UInt64,
        contextEpoch: UInt64 = 0,
        occurredAtMilliseconds: UInt64 = 0,
        importance: CharacterEventImportance,
        kind: CharacterEventKind
    ) {
        protocolVersion = CharacterProtocol.version
        self.sequence = sequence
        self.contextEpoch = contextEpoch
        self.occurredAtMilliseconds = occurredAtMilliseconds
        self.importance = importance
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey {
        case protocolVersion
        case sequence
        case contextEpoch
        case occurredAtMilliseconds
        case importance
        case kind
        case completion
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .protocolVersion)
        guard version == CharacterProtocol.version else {
            throw DecodingError.dataCorruptedError(
                forKey: .protocolVersion,
                in: container,
                debugDescription: "Unsupported protocol version."
            )
        }
        protocolVersion = version
        sequence = try container.decode(CanonicalUInt64.self, forKey: .sequence).value
        contextEpoch = try container.decode(CanonicalUInt64.self, forKey: .contextEpoch).value
        occurredAtMilliseconds = try container
            .decode(CanonicalUInt64.self, forKey: .occurredAtMilliseconds).value
        importance = try container.decode(CharacterEventImportance.self, forKey: .importance)
        let rawKind = try container.decode(String.self, forKey: .kind)
        switch rawKind {
        case "turnCompleted":
            try requireExactKeys(
                Self.commonKeys + ["completion"],
                from: decoder
            )
            kind = .turnCompleted(
                try container.decode(CharacterTurnCompletion.self, forKey: .completion)
            )
        case "turnInterrupted":
            try requireExactKeys(
                Self.commonKeys,
                from: decoder
            )
            kind = .turnInterrupted
        case "turnFailed":
            try requireExactKeys(
                Self.commonKeys,
                from: decoder
            )
            kind = .turnFailed
        case "requestArrived":
            try requireExactKeys(
                Self.commonKeys,
                from: decoder
            )
            kind = .requestArrived
        case "exceptionalSuccess":
            try requireExactKeys(Self.commonKeys, from: decoder)
            kind = .exceptionalSuccess
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "Unknown event kind."
            )
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(protocolVersion, forKey: .protocolVersion)
        try container.encode(CanonicalUInt64(sequence), forKey: .sequence)
        try container.encode(CanonicalUInt64(contextEpoch), forKey: .contextEpoch)
        try container.encode(
            CanonicalUInt64(occurredAtMilliseconds),
            forKey: .occurredAtMilliseconds
        )
        try container.encode(importance, forKey: .importance)
        switch kind {
        case let .turnCompleted(completion):
            try container.encode("turnCompleted", forKey: .kind)
            try container.encode(completion, forKey: .completion)
        case .turnInterrupted:
            try container.encode("turnInterrupted", forKey: .kind)
        case .turnFailed:
            try container.encode("turnFailed", forKey: .kind)
        case .requestArrived:
            try container.encode("requestArrived", forKey: .kind)
        case .exceptionalSuccess:
            try container.encode("exceptionalSuccess", forKey: .kind)
        }
    }

    var propertyList: [String: Any] {
        var result: [String: Any] = [
            "protocolVersion": protocolVersion,
            "sequence": String(sequence),
            "contextEpoch": String(contextEpoch),
            "occurredAtMilliseconds": String(occurredAtMilliseconds),
            "importance": importance.rawValue,
        ]
        switch kind {
        case let .turnCompleted(completion):
            result["kind"] = "turnCompleted"
            result["completion"] = completion.rawValue
        case .turnInterrupted:
            result["kind"] = "turnInterrupted"
        case .turnFailed:
            result["kind"] = "turnFailed"
        case .requestArrived:
            result["kind"] = "requestArrived"
        case .exceptionalSuccess:
            result["kind"] = "exceptionalSuccess"
        }
        return result
    }

    private static let commonKeys = [
        "protocolVersion",
        "sequence",
        "contextEpoch",
        "occurredAtMilliseconds",
        "importance",
        "kind",
    ]
}

struct CharacterPanelTarget: Codable, Equatable, Sendable {
    let x: Double
    let y: Double

    init?(x: Double, y: Double) {
        guard Self.hasValidCoordinates(x: x, y: y) else {
            return nil
        }
        self.x = x
        self.y = y
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case x
        case y
    }

    init(from decoder: any Decoder) throws {
        try requireExactKeys(CodingKeys.allCases.map(\.rawValue), from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let x = try container.decode(Double.self, forKey: .x)
        let y = try container.decode(Double.self, forKey: .y)
        guard let value = CharacterPanelTarget(x: x, y: y) else {
            throw DecodingError.dataCorruptedError(
                forKey: .x,
                in: container,
                debugDescription: "Panel target coordinates must be finite and normalized."
            )
        }
        self = value
    }

    var propertyList: [String: Any] { ["x": x, "y": y] }

    fileprivate static func hasValidCoordinates(x: Double, y: Double) -> Bool {
        x.isFinite && y.isFinite && (0...1).contains(x) && (0...1).contains(y)
    }
}

struct CharacterPointer: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    let directInteraction: Bool

    init?(x: Double, y: Double, directInteraction: Bool = false) {
        guard CharacterPanelTarget.hasValidCoordinates(x: x, y: y) else { return nil }
        self.x = x
        self.y = y
        self.directInteraction = directInteraction
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case x
        case y
        case directInteraction
    }

    init(from decoder: any Decoder) throws {
        try requireExactKeys(CodingKeys.allCases.map(\.rawValue), from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let x = try container.decode(Double.self, forKey: .x)
        let y = try container.decode(Double.self, forKey: .y)
        let directInteraction = try container.decode(Bool.self, forKey: .directInteraction)
        guard let value = CharacterPointer(
            x: x,
            y: y,
            directInteraction: directInteraction
        ) else {
            throw DecodingError.dataCorruptedError(
                forKey: .x,
                in: container,
                debugDescription: "Pointer coordinates must be finite and normalized."
            )
        }
        self = value
    }

    var propertyList: [String: Any] {
        ["x": x, "y": y, "directInteraction": directInteraction]
    }
}

enum CharacterLoadFailureCategory: String, CaseIterable, Equatable, Sendable {
    case asset
    case bootstrap
    case `protocol`
    case runtime
    case webgl
    case unknown
}

enum CharacterRendererMessage: Equatable, Sendable {
    case ready(runtimeID: String)
    case loadFailed(category: CharacterLoadFailureCategory, diagnostic: String)
    case contextLost
    case contextRestored
    case reactionCompleted(sequence: UInt64)
}

enum CharacterRendererMessageValidationError: Error, Equatable, Sendable {
    case invalid
}

enum CharacterRendererMessageValidator {
    static let maximumDiagnosticUTF8Bytes = 128
    static let maximumRuntimeIDUTF8Bytes = 128

    static func validate(
        _ body: Any
    ) -> Result<CharacterRendererMessage, CharacterRendererMessageValidationError> {
        guard let object = body as? [String: Any], let kind = object["kind"] as? String else {
            return .failure(.invalid)
        }
        switch kind {
        case "ready":
            guard
                hasExactKeys(object, ["kind", "runtimeID", "protocolVersion"]),
                exactInteger(object["protocolVersion"]) == CharacterProtocol.version,
                let runtimeID = object["runtimeID"] as? String,
                !runtimeID.isEmpty,
                runtimeID.utf8.count <= maximumRuntimeIDUTF8Bytes
            else { return .failure(.invalid) }
            return .success(.ready(runtimeID: runtimeID))

        case "loadFailed":
            guard
                hasExactKeys(object, ["kind", "category", "diagnostic"]),
                let rawCategory = object["category"] as? String,
                let category = CharacterLoadFailureCategory(rawValue: rawCategory),
                let diagnostic = object["diagnostic"] as? String,
                diagnostic.utf8.count <= maximumDiagnosticUTF8Bytes
            else { return .failure(.invalid) }
            return .success(.loadFailed(category: category, diagnostic: diagnostic))

        case "contextLost":
            guard hasExactKeys(object, ["kind"]) else { return .failure(.invalid) }
            return .success(.contextLost)

        case "contextRestored":
            guard hasExactKeys(object, ["kind"]) else { return .failure(.invalid) }
            return .success(.contextRestored)

        case "reactionCompleted":
            guard
                hasExactKeys(object, ["kind", "sequence"]),
                let rawSequence = object["sequence"] as? String,
                let sequence = CanonicalUInt64.parse(rawSequence)
            else { return .failure(.invalid) }
            return .success(.reactionCompleted(sequence: sequence))

        default:
            return .failure(.invalid)
        }
    }

    private static func hasExactKeys(_ object: [String: Any], _ keys: Set<String>) -> Bool {
        Set(object.keys) == keys
    }

    private static func exactInteger(_ value: Any?) -> Int? {
        guard
            let number = value as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID()
        else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double.rounded() == double, let result = Int(exactly: double) else {
            return nil
        }
        return result
    }
}

private struct ArbitraryCodingKey: CodingKey {
    let stringValue: String
    let intValue: Int?

    init?(stringValue: String) {
        self.stringValue = stringValue
        intValue = nil
    }

    init?(intValue: Int) {
        stringValue = String(intValue)
        self.intValue = intValue
    }
}

private func requireExactKeys(_ expected: [String], from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: ArbitraryCodingKey.self)
    guard Set(container.allKeys.map(\.stringValue)) == Set(expected) else {
        throw DecodingError.dataCorrupted(
            DecodingError.Context(
                codingPath: decoder.codingPath,
                debugDescription: "Object keys did not match the protocol schema."
            )
        )
    }
}
