import Foundation

enum CharacterProtocolError: Error, Equatable, Sendable {
    case commandTooLarge
    case callbackTooLarge
    case invalidOperation
    case malformedPayload
    case unknownFields
    case unsupportedVersion
    case invalidValue(String)
    case missingCapabilities
    case metricsUnavailable
    case errorMessageTooLong
}

enum CharacterOperation: String, CaseIterable, Codable, Sendable {
    case configure
    case setIntent
    case react
    case setAttentionTarget
    case setVisibility
    case dispose
}

enum CharacterAvatar: String, CaseIterable, Codable, Sendable {
    case female
    case male
}

enum CharacterBaseState: String, CaseIterable, Codable, Sendable {
    case offline
    case connecting
    case ready
    case working
    case speaking
    case waitingForApproval
    case waitingForInput
    case error
}

enum CharacterMood: String, CaseIterable, Codable, Sendable {
    case neutral
    case curious
    case focused
    case pleased
    case concerned
    case surprised
}

enum CharacterReaction: String, CaseIterable, Codable, Sendable {
    case greeting
    case acknowledge
    case success
    case rejection
    case interruption
    case click
    case pet
    case playfulDanceArms
    case playfulDanceSnake
}

enum CharacterAttentionMode: String, CaseIterable, Codable, Sendable {
    case none
    case cursor
    case controlsPanel
    case speechBubble
}

struct CharacterConfiguration: Equatable, Sendable {
    let avatar: CharacterAvatar
    let reduceMotion: Bool
    let maximumPixelRatio: Double
}

struct CharacterIntent: Equatable, Sendable {
    let base: CharacterBaseState
    let mood: CharacterMood
    let speaking: Bool
    let attention: CharacterAttentionMode
}

struct CharacterReactionRequest: Equatable, Sendable {
    let reaction: CharacterReaction
    let sequence: Int64
}

struct CharacterAttentionTarget: Equatable, Sendable {
    let x: Double
    let y: Double
    let active: Bool
}

enum CharacterCommand: Equatable, Sendable {
    case configure(CharacterConfiguration)
    case setIntent(CharacterIntent)
    case react(CharacterReactionRequest)
    case setAttentionTarget(CharacterAttentionTarget)
    case setVisibility(Bool)
    case dispose
}

struct CharacterReadyCallback: Equatable, Sendable {
    let capabilities: [String]
}

struct CharacterErrorCallback: Equatable, Sendable {
    let code: String
    let message: String
    let recoverable: Bool
}

struct CharacterMetricsCallback: Equatable, Sendable {
    let counters: [String: Int64]
}

enum CharacterCallback: Equatable, Sendable {
    case ready(CharacterReadyCallback)
    case error(CharacterErrorCallback)
    case metrics(CharacterMetricsCallback)
}

enum CharacterProtocolV1 {
    static let version = 1
    static let maximumCommandBytes = 16 * 1024
    static let maximumCallbackBytes = 4 * 1024
    static let maximumErrorMessageScalars = 512
    static let maximumSafeInteger: Int64 = 9_007_199_254_740_991

    static func validateCommand(
        operation rawOperation: String,
        payload: JSONValue
    ) throws -> CharacterCommand {
        let envelope: JSONValue = .object([
            "operation": .string(rawOperation),
            "payload": payload,
        ])
        let encoded: Data
        do {
            encoded = try JSONEncoder().encode(envelope)
        } catch {
            throw CharacterProtocolError.malformedPayload
        }
        guard encoded.count <= maximumCommandBytes else {
            throw CharacterProtocolError.commandTooLarge
        }
        guard let operation = CharacterOperation(rawValue: rawOperation) else {
            throw CharacterProtocolError.invalidOperation
        }
        let object = try requireObject(payload)

        switch operation {
        case .configure:
            try requireExactKeys(
                object,
                ["protocolVersion", "avatar", "reduceMotion", "maximumPixelRatio"]
            )
            try requireVersion(object)
            return .configure(
                CharacterConfiguration(
                    avatar: try requireEnum(object["avatar"], as: CharacterAvatar.self),
                    reduceMotion: try requireBool(object["reduceMotion"], name: "reduceMotion"),
                    maximumPixelRatio: try requireFiniteNumber(
                        object["maximumPixelRatio"],
                        range: 0.5 ... 1.5,
                        name: "maximumPixelRatio"
                    )
                )
            )
        case .setIntent:
            try requireExactKeys(
                object,
                ["protocolVersion", "base", "mood", "speaking", "attention"]
            )
            try requireVersion(object)
            return .setIntent(
                CharacterIntent(
                    base: try requireEnum(object["base"], as: CharacterBaseState.self),
                    mood: try requireEnum(object["mood"], as: CharacterMood.self),
                    speaking: try requireBool(object["speaking"], name: "speaking"),
                    attention: try requireEnum(
                        object["attention"],
                        as: CharacterAttentionMode.self
                    )
                )
            )
        case .react:
            try requireExactKeys(object, ["protocolVersion", "reaction", "sequence"])
            try requireVersion(object)
            return .react(
                CharacterReactionRequest(
                    reaction: try requireEnum(object["reaction"], as: CharacterReaction.self),
                    sequence: try requireSafeInteger(
                        object["sequence"],
                        range: 1 ... maximumSafeInteger,
                        name: "sequence"
                    )
                )
            )
        case .setAttentionTarget:
            try requireExactKeys(object, ["protocolVersion", "x", "y", "active"])
            try requireVersion(object)
            return .setAttentionTarget(
                CharacterAttentionTarget(
                    x: try requireFiniteNumber(object["x"], range: -1 ... 1, name: "x"),
                    y: try requireFiniteNumber(object["y"], range: -1 ... 1, name: "y"),
                    active: try requireBool(object["active"], name: "active")
                )
            )
        case .setVisibility:
            try requireExactKeys(object, ["protocolVersion", "visible"])
            try requireVersion(object)
            return .setVisibility(try requireBool(object["visible"], name: "visible"))
        case .dispose:
            try requireExactKeys(object, ["protocolVersion"])
            try requireVersion(object)
            return .dispose
        }
    }

    static func validateCallback(
        _ data: Data,
        allowMetrics: Bool = false
    ) throws -> CharacterCallback {
        guard data.count <= maximumCallbackBytes else {
            throw CharacterProtocolError.callbackTooLarge
        }
        let value: JSONValue
        do {
            value = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            throw CharacterProtocolError.malformedPayload
        }
        let object = try requireObject(value)
        guard let type = object["type"]?.stringValue else {
            throw CharacterProtocolError.invalidValue("type")
        }

        switch type {
        case "ready":
            try requireExactKeys(object, ["type", "protocolVersion", "capabilities"])
            try requireVersion(object)
            guard let values = object["capabilities"]?.arrayValue else {
                throw CharacterProtocolError.invalidValue("capabilities")
            }
            let capabilities = try values.map { value -> String in
                guard let string = value.stringValue, !string.isEmpty else {
                    throw CharacterProtocolError.invalidValue("capability")
                }
                return string
            }
            guard Set(capabilities).count == capabilities.count else {
                throw CharacterProtocolError.invalidValue("capabilities")
            }
            let required = Set(CharacterOperation.allCases.map(\.rawValue))
            guard required.isSubset(of: Set(capabilities)) else {
                throw CharacterProtocolError.missingCapabilities
            }
            return .ready(CharacterReadyCallback(capabilities: capabilities))
        case "error":
            try requireExactKeys(
                object,
                ["type", "protocolVersion", "code", "message", "recoverable"]
            )
            try requireVersion(object)
            guard let code = object["code"]?.stringValue, !code.isEmpty else {
                throw CharacterProtocolError.invalidValue("code")
            }
            guard let message = object["message"]?.stringValue else {
                throw CharacterProtocolError.invalidValue("message")
            }
            guard message.unicodeScalars.count <= maximumErrorMessageScalars else {
                throw CharacterProtocolError.errorMessageTooLong
            }
            return .error(
                CharacterErrorCallback(
                    code: code,
                    message: message,
                    recoverable: try requireBool(object["recoverable"], name: "recoverable")
                )
            )
        case "metrics":
            guard allowMetrics else {
                throw CharacterProtocolError.metricsUnavailable
            }
            try requireExactKeys(object, ["type", "protocolVersion", "counters"])
            try requireVersion(object)
            let rawCounters = try requireObject(
                object["counters"] ?? .null
            )
            var counters: [String: Int64] = [:]
            for (name, value) in rawCounters {
                guard !name.isEmpty else {
                    throw CharacterProtocolError.invalidValue("counter name")
                }
                counters[name] = try requireSafeInteger(
                    value,
                    range: 0 ... maximumSafeInteger,
                    name: "counter"
                )
            }
            return .metrics(CharacterMetricsCallback(counters: counters))
        default:
            throw CharacterProtocolError.invalidValue("type")
        }
    }

    private static func requireObject(_ value: JSONValue) throws -> [String: JSONValue] {
        guard let object = value.objectValue else {
            throw CharacterProtocolError.malformedPayload
        }
        return object
    }

    private static func requireExactKeys(
        _ object: [String: JSONValue],
        _ expected: Set<String>
    ) throws {
        guard Set(object.keys) == expected else {
            throw CharacterProtocolError.unknownFields
        }
    }

    private static func requireVersion(_ object: [String: JSONValue]) throws {
        guard object["protocolVersion"]?.integerValue == version else {
            throw CharacterProtocolError.unsupportedVersion
        }
    }

    private static func requireEnum<Value: RawRepresentable>(
        _ value: JSONValue?,
        as type: Value.Type
    ) throws -> Value where Value.RawValue == String {
        guard let rawValue = value?.stringValue, let result = Value(rawValue: rawValue) else {
            throw CharacterProtocolError.invalidValue("enum")
        }
        return result
    }

    private static func requireBool(_ value: JSONValue?, name: String) throws -> Bool {
        guard let result = value?.boolValue else {
            throw CharacterProtocolError.invalidValue(name)
        }
        return result
    }

    private static func requireFiniteNumber(
        _ value: JSONValue?,
        range: ClosedRange<Double>,
        name: String
    ) throws -> Double {
        guard case let .number(number) = value, number.isFinite, range.contains(number) else {
            throw CharacterProtocolError.invalidValue(name)
        }
        return number
    }

    private static func requireSafeInteger(
        _ value: JSONValue?,
        range: ClosedRange<Int64>,
        name: String
    ) throws -> Int64 {
        guard let integer = value?.int64Value, range.contains(integer) else {
            throw CharacterProtocolError.invalidValue(name)
        }
        return integer
    }
}
