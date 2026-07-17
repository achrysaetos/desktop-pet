import Foundation
import Testing
@testable import DesktopPet

@MainActor
struct CharacterCommandBridgeTests {
    @Test
    func serializerProducesValidatedTypedArguments() throws {
        let configuration = CharacterConfiguration(
            avatar: .female,
            reduceMotion: true,
            maximumPixelRatio: 1.25
        )

        let serialized = try CharacterCommandSerializer.serialize(.configure(configuration))

        #expect(serialized.operation == .configure)
        #expect(
            serialized.payload == .object([
                "avatar": .string("female"),
                "maximumPixelRatio": .number(1.25),
                "protocolVersion": .number(1),
                "reduceMotion": .bool(true),
            ])
        )
        #expect(serialized.arguments.keys.sorted() == ["operation", "payload"])
        #expect(serialized.arguments["operation"] as? String == "configure")

        let payload = try #require(serialized.arguments["payload"] as? [String: Any])
        #expect(payload["avatar"] as? String == "female")
        #expect((payload["maximumPixelRatio"] as? NSNumber)?.doubleValue == 1.25)
        #expect((payload["reduceMotion"] as? NSNumber)?.boolValue == true)
        #expect((payload["protocolVersion"] as? NSNumber)?.intValue == 1)
    }

    @Test
    func preReadyCoalescingRetainsLatestStateAndDropsReactions() async throws {
        let caller = RecordingCharacterJavaScriptCaller()
        let bridge = CharacterCommandBridge(caller: caller)

        await bridge.configure(configuration(avatar: .female))
        await bridge.configure(configuration(avatar: .male))
        await bridge.setIntent(intent(mood: .curious))
        await bridge.setIntent(intent(mood: .pleased))
        await bridge.setAttentionTarget(.init(x: 0.2, y: -0.4, active: true))
        await bridge.setAttentionTarget(.init(x: 0, y: 0, active: false))
        await bridge.setVisibility(false)
        await bridge.setVisibility(true)
        await bridge.react(.init(reaction: .pet, sequence: 1))

        #expect(caller.calls.isEmpty)

        await bridge.markReady()

        #expect(caller.calls.map(\.operation) == [
            .configure,
            .setIntent,
            .setAttentionTarget,
            .setVisibility,
        ])
        #expect(caller.calls[0].payload.objectValue?["avatar"] == .string("male"))
        #expect(caller.calls[1].payload.objectValue?["mood"] == .string("pleased"))
        #expect(caller.calls[2].payload.objectValue?["active"] == .bool(false))
        #expect(caller.calls[3].payload.objectValue?["visible"] == .bool(true))
    }

    @Test
    func readyBridgeKeepsOnlyNewestReactionWaitingBehindAnInFlightCall() async throws {
        let caller = RecordingCharacterJavaScriptCaller()
        let bridge = CharacterCommandBridge(caller: caller)
        await bridge.markReady()

        caller.suspendNextCall()
        let first = Task { await bridge.react(.init(reaction: .pet, sequence: 1)) }
        await caller.waitUntilCallCount(1)

        await bridge.react(.init(reaction: .success, sequence: 2))
        await bridge.react(.init(reaction: .playfulDanceArms, sequence: 3))
        caller.resumeSuspendedCall()
        await first.value

        #expect(caller.calls.map(\.operation) == [.react, .react])
        #expect(caller.calls[0].payload.objectValue?["sequence"] == .number(1))
        #expect(caller.calls[1].payload.objectValue?["sequence"] == .number(3))
        #expect(caller.calls[1].payload.objectValue?["reaction"] == .string("playfulDanceArms"))
    }

    @Test
    func commandCompletedByAnOldReadyGenerationIsResentToTheNewGeneration() async throws {
        let caller = RecordingCharacterJavaScriptCaller()
        let bridge = CharacterCommandBridge(caller: caller)
        await bridge.markReady()

        caller.suspendNextCall()
        let configure = Task {
            await bridge.configure(configuration(avatar: .female))
        }
        await caller.waitUntilCallCount(1)

        bridge.markNotReady()
        await bridge.markReady()
        caller.resumeSuspendedCall()
        await configure.value

        #expect(caller.calls.map(\.operation) == [.configure, .configure])
    }

    @Test
    func commandRejectedByAnOldReadyGenerationDoesNotFailTheNewGeneration() async throws {
        let caller = RecordingCharacterJavaScriptCaller()
        let bridge = CharacterCommandBridge(caller: caller)
        var failureCount = 0
        bridge.onFailure = { _ in failureCount += 1 }
        await bridge.markReady()

        caller.suspendNextCall()
        let configure = Task {
            await bridge.configure(configuration(avatar: .female))
        }
        await caller.waitUntilCallCount(1)

        bridge.markNotReady()
        await bridge.markReady()
        caller.failSuspendedCall()
        await configure.value

        #expect(failureCount == 0)
        #expect(caller.calls.map(\.operation) == [.configure, .configure])
    }

    @Test
    func rejectedSwitchDoesNotDiscardNewerConfigurationQueuedInFlight() async throws {
        let caller = RecordingCharacterJavaScriptCaller()
        let bridge = CharacterCommandBridge(caller: caller)
        var retainedActiveAvatar = false
        bridge.onFailure = { error in
            guard let rejection = error as? CharacterCommandRejection,
                  case let .avatarConfigurationFailed(_, retained) = rejection else { return }
            retainedActiveAvatar = retained
        }
        await bridge.markReady()
        await bridge.configure(configuration(avatar: .female))

        caller.suspendNextCall()
        let rejectedSwitch = Task {
            await bridge.configure(configuration(avatar: .male))
        }
        await caller.waitUntilCallCount(2)

        await bridge.configure(.init(
            avatar: .female,
            reduceMotion: true,
            maximumPixelRatio: 1.25
        ))
        caller.failSuspendedCall(with: CharacterCommandRejection.avatarConfigurationFailed(
            "avatar unusable",
            retainedActiveAvatar: false
        ))
        await rejectedSwitch.value
        await bridge.setVisibility(false)

        #expect(retainedActiveAvatar)
        #expect(caller.calls.map(\.operation) == [
            .configure,
            .configure,
            .configure,
            .setVisibility,
        ])
        #expect(caller.calls[2].payload.objectValue?["avatar"] == .string("female"))
        #expect(caller.calls[2].payload.objectValue?["reduceMotion"] == .bool(true))
        #expect(caller.calls[3].payload.objectValue?["visible"] == .bool(false))
    }

    @Test
    func configurationLifecycleReportsAppliedAndCurrentRejectedAvatar() async throws {
        let caller = RecordingCharacterJavaScriptCaller()
        let bridge = CharacterCommandBridge(caller: caller)
        var applied: [CharacterAvatar] = []
        var rejected: [CharacterAvatar] = []
        bridge.onConfigurationApplied = { applied.append($0.avatar) }
        bridge.onConfigurationRejected = { configuration, _ in
            rejected.append(configuration.avatar)
        }
        await bridge.markReady()
        await bridge.configure(configuration(avatar: .female))

        caller.suspendNextCall()
        let switchAvatar = Task {
            await bridge.configure(self.configuration(avatar: .male))
        }
        await caller.waitUntilCallCount(2)
        caller.failSuspendedCall(with: CharacterCommandRejection.avatarConfigurationFailed(
            "avatar unusable",
            retainedActiveAvatar: false
        ))
        await switchAvatar.value

        #expect(applied == [.female])
        #expect(rejected == [.male])
    }

    @Test
    func rejectedFirstSelectionQueuesDurableAvatarForRetry() async throws {
        let caller = RecordingCharacterJavaScriptCaller()
        let bridge = CharacterCommandBridge(caller: caller)
        let durableAvatar = CharacterAvatar.female
        var requestedAvatar: CharacterAvatar? = .male
        var recoveryTask: Task<Void, Never>?
        bridge.onConfigurationRejected = { configuration, rejection in
            guard case let .avatarConfigurationFailed(_, retainedActiveAvatar) = rejection,
                  CharacterAvatarSelectionPolicy.shouldRestoreDurableAvatar(
                    rejected: configuration.avatar,
                    requested: requestedAvatar,
                    retainedActiveAvatar: retainedActiveAvatar
                  ) else { return }
            requestedAvatar = nil
            recoveryTask = Task {
                await bridge.configure(self.configuration(avatar: durableAvatar))
            }
        }
        await bridge.markReady()

        caller.suspendNextCall()
        let rejectedSelection = Task {
            await bridge.configure(self.configuration(avatar: .male))
        }
        await caller.waitUntilCallCount(1)
        caller.failSuspendedCall(with: CharacterCommandRejection.avatarConfigurationFailed(
            "avatar unusable",
            retainedActiveAvatar: false
        ))
        await rejectedSelection.value
        await recoveryTask?.value

        await bridge.markReady()

        #expect(requestedAvatar == nil)
        #expect(caller.calls.map(\.operation) == [.configure, .configure])
        #expect(caller.calls[1].payload.objectValue?["avatar"] == .string("female"))
    }

    @Test
    func disposeIsTerminalAndEmittedAtMostOnce() async throws {
        let caller = RecordingCharacterJavaScriptCaller()
        let bridge = CharacterCommandBridge(caller: caller)
        await bridge.markReady()

        await bridge.dispose()
        await bridge.dispose()
        await bridge.configure(configuration(avatar: .female))
        await bridge.react(.init(reaction: .pet, sequence: 4))
        await bridge.markReady()

        #expect(caller.calls.map(\.operation) == [.dispose])
        #expect(bridge.isDisposed)
    }

    private func configuration(avatar: CharacterAvatar) -> CharacterConfiguration {
        .init(
            avatar: avatar,
            reduceMotion: false,
            maximumPixelRatio: 1
        )
    }

    private func intent(mood: CharacterMood) -> CharacterIntent {
        .init(base: .ready, mood: mood, speaking: false, attention: .none)
    }
}

@MainActor
private final class RecordingCharacterJavaScriptCaller: CharacterJavaScriptCalling {
    private(set) var calls: [SerializedCharacterCommand] = []
    private var shouldSuspendNextCall = false
    private var suspendedContinuation: CheckedContinuation<Void, Never>?
    private var suspendedError: Error?

    func call(_ command: SerializedCharacterCommand) async throws {
        calls.append(command)

        guard shouldSuspendNextCall else { return }
        shouldSuspendNextCall = false
        await withCheckedContinuation { continuation in
            suspendedContinuation = continuation
        }
        if let suspendedError {
            self.suspendedError = nil
            throw suspendedError
        }
    }

    func suspendNextCall() {
        shouldSuspendNextCall = true
    }

    func resumeSuspendedCall() {
        suspendedContinuation?.resume()
        suspendedContinuation = nil
    }

    func failSuspendedCall(
        with error: Error = RecordingCharacterJavaScriptCallerError.rejected
    ) {
        suspendedError = error
        resumeSuspendedCall()
    }

    func waitUntilCallCount(_ expectedCount: Int) async {
        for _ in 0..<100 where calls.count < expectedCount {
            await Task.yield()
        }
    }
}

private enum RecordingCharacterJavaScriptCallerError: Error {
    case rejected
}
