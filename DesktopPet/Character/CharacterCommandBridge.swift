import Foundation

@MainActor
struct SerializedCharacterCommand {
    let operation: CharacterOperation
    let payload: JSONValue
    let arguments: [String: Any]
}

@MainActor
enum CharacterCommandSerializer {
    static func serialize(_ command: CharacterCommand) throws -> SerializedCharacterCommand {
        let operation: CharacterOperation
        let payload: JSONValue

        switch command {
        case let .configure(configuration):
            operation = .configure
            payload = .object([
                "protocolVersion": .number(Double(CharacterProtocolV1.version)),
                "avatar": .string(configuration.avatar.rawValue),
                "reduceMotion": .bool(configuration.reduceMotion),
                "maximumPixelRatio": .number(configuration.maximumPixelRatio),
            ])
        case let .setIntent(intent):
            operation = .setIntent
            payload = .object([
                "protocolVersion": .number(Double(CharacterProtocolV1.version)),
                "base": .string(intent.base.rawValue),
                "mood": .string(intent.mood.rawValue),
                "speaking": .bool(intent.speaking),
                "attention": .string(intent.attention.rawValue),
            ])
        case let .react(request):
            operation = .react
            payload = .object([
                "protocolVersion": .number(Double(CharacterProtocolV1.version)),
                "reaction": .string(request.reaction.rawValue),
                "sequence": .number(Double(request.sequence)),
            ])
        case let .setAttentionTarget(target):
            operation = .setAttentionTarget
            payload = .object([
                "protocolVersion": .number(Double(CharacterProtocolV1.version)),
                "x": .number(target.x),
                "y": .number(target.y),
                "active": .bool(target.active),
            ])
        case let .setVisibility(visible):
            operation = .setVisibility
            payload = .object([
                "protocolVersion": .number(Double(CharacterProtocolV1.version)),
                "visible": .bool(visible),
            ])
        case .dispose:
            operation = .dispose
            payload = .object([
                "protocolVersion": .number(Double(CharacterProtocolV1.version)),
            ])
        }

        guard try CharacterProtocolV1.validateCommand(
            operation: operation.rawValue,
            payload: payload
        ) == command else {
            throw CharacterProtocolError.malformedPayload
        }

        return SerializedCharacterCommand(
            operation: operation,
            payload: payload,
            arguments: [
                "operation": operation.rawValue,
                "payload": propertyListValue(payload),
            ]
        )
    }

    private static func propertyListValue(_ value: JSONValue) -> Any {
        switch value {
        case .null:
            NSNull()
        case let .bool(value):
            NSNumber(value: value)
        case let .number(value):
            NSNumber(value: value)
        case let .string(value):
            value
        case let .array(values):
            values.map(propertyListValue)
        case let .object(values):
            values.mapValues(propertyListValue)
        }
    }
}

@MainActor
protocol CharacterJavaScriptCalling: AnyObject {
    func call(_ command: SerializedCharacterCommand) async throws
}

enum CharacterCommandRejection: Error, Equatable {
    case avatarConfigurationFailed(String, retainedActiveAvatar: Bool)
}

@MainActor
final class CharacterCommandBridge {
    var onFailure: ((Error) -> Void)?
    var onConfigurationApplied: ((CharacterConfiguration) -> Void)?
    var onConfigurationRejected: ((CharacterConfiguration, CharacterCommandRejection) -> Void)?

    private let caller: CharacterJavaScriptCalling
    private var isReady = false
    private var readyGeneration = 0
    private(set) var isDisposed = false
    private var isDraining = false
    private var didEmitDispose = false
    private var disposeWaiters: [CheckedContinuation<Void, Never>] = []

    private var latestConfiguration: CharacterConfiguration?
    private var latestIntent: CharacterIntent?
    private var latestAttentionTarget: CharacterAttentionTarget?
    private var latestVisibility: Bool?
    private var pendingReaction: CharacterReactionRequest?

    private var sentConfiguration: CharacterConfiguration?
    private var sentIntent: CharacterIntent?
    private var sentAttentionTarget: CharacterAttentionTarget?
    private var sentVisibility: Bool?

    init(caller: CharacterJavaScriptCalling) {
        self.caller = caller
    }

    func configure(_ configuration: CharacterConfiguration) async {
        guard !isDisposed else { return }
        latestConfiguration = configuration
        await drain()
    }

    func setIntent(_ intent: CharacterIntent) async {
        guard !isDisposed else { return }
        latestIntent = intent
        await drain()
    }

    func setAttentionTarget(_ target: CharacterAttentionTarget) async {
        guard !isDisposed else { return }
        latestAttentionTarget = target
        await drain()
    }

    func setVisibility(_ visible: Bool) async {
        guard !isDisposed else { return }
        latestVisibility = visible
        await drain()
    }

    func react(_ reaction: CharacterReactionRequest) async {
        guard !isDisposed, isReady else { return }
        pendingReaction = reaction
        await drain()
    }

    func markReady() async {
        guard !isDisposed else { return }
        isReady = true
        await drain()
    }

    func markNotReady() {
        guard !isDisposed else { return }
        isReady = false
        readyGeneration &+= 1
        pendingReaction = nil
        resetSentState()
    }

    func dispose() async {
        guard !isDisposed else { return }
        isDisposed = true
        isReady = false
        pendingReaction = nil

        if isDraining {
            await withCheckedContinuation { continuation in
                disposeWaiters.append(continuation)
            }
        } else {
            await emitDispose()
        }
    }

    private func drain() async {
        guard isReady, !isDisposed, !isDraining else { return }
        isDraining = true

        while isReady, !isDisposed, let command = nextCommand() {
            let commandGeneration = readyGeneration
            do {
                try await caller.call(CharacterCommandSerializer.serialize(command))
                if isReady,
                   !isDisposed,
                   commandGeneration == readyGeneration {
                    recordSent(command)
                }
            } catch {
                if commandGeneration != readyGeneration {
                    continue
                }
                if let rejection = error as? CharacterCommandRejection,
                   case let .avatarConfigurationFailed(message, _) = rejection,
                   case let .configure(configuration) = command {
                    let isCurrentConfiguration = latestConfiguration == configuration
                    if sentConfiguration != nil {
                        retainActiveConfiguration(afterRejecting: configuration)
                        let retainedRejection = CharacterCommandRejection.avatarConfigurationFailed(
                            message,
                            retainedActiveAvatar: true
                        )
                        if isCurrentConfiguration {
                            onConfigurationRejected?(configuration, retainedRejection)
                        }
                        onFailure?(retainedRejection)
                        continue
                    }
                    if !isCurrentConfiguration {
                        continue
                    }
                    onConfigurationRejected?(configuration, rejection)
                }
                isReady = false
                pendingReaction = nil
                resetSentState()
                isDraining = false
                onFailure?(error)
                return
            }
        }

        isDraining = false
        if isDisposed {
            await emitDispose()
        }
    }

    private func retainActiveConfiguration(
        afterRejecting rejectedConfiguration: CharacterConfiguration
    ) {
        guard latestConfiguration == rejectedConfiguration,
              let sentConfiguration else { return }

        let retainedConfiguration = CharacterConfiguration(
            avatar: sentConfiguration.avatar,
            reduceMotion: rejectedConfiguration.reduceMotion,
            maximumPixelRatio: rejectedConfiguration.maximumPixelRatio
        )
        latestConfiguration = retainedConfiguration
        self.sentConfiguration = retainedConfiguration
    }

    private func nextCommand() -> CharacterCommand? {
        if let latestConfiguration, latestConfiguration != sentConfiguration {
            return .configure(latestConfiguration)
        }
        if let latestIntent, latestIntent != sentIntent {
            return .setIntent(latestIntent)
        }
        if let latestAttentionTarget, latestAttentionTarget != sentAttentionTarget {
            return .setAttentionTarget(latestAttentionTarget)
        }
        if let latestVisibility, latestVisibility != sentVisibility {
            return .setVisibility(latestVisibility)
        }
        if let pendingReaction {
            return .react(pendingReaction)
        }
        return nil
    }

    private func recordSent(_ command: CharacterCommand) {
        switch command {
        case let .configure(configuration):
            sentConfiguration = configuration
            onConfigurationApplied?(configuration)
        case let .setIntent(intent):
            sentIntent = intent
        case let .setAttentionTarget(target):
            sentAttentionTarget = target
        case let .setVisibility(visible):
            sentVisibility = visible
        case let .react(reaction):
            if pendingReaction == reaction {
                pendingReaction = nil
            }
        case .dispose:
            break
        }
    }

    private func resetSentState() {
        sentConfiguration = nil
        sentIntent = nil
        sentAttentionTarget = nil
        sentVisibility = nil
    }

    private func emitDispose() async {
        guard !didEmitDispose else {
            resumeDisposeWaiters()
            return
        }
        didEmitDispose = true
        try? await caller.call(CharacterCommandSerializer.serialize(.dispose))
        resumeDisposeWaiters()
    }

    private func resumeDisposeWaiters() {
        let waiters = disposeWaiters
        disposeWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}
