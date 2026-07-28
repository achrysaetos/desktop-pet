import Combine
import Foundation

@MainActor
final class LiveVoiceCoordinator: ObservableObject {
    typealias HostFactory = @MainActor (
        _ generation: UInt64,
        _ mount: any VoiceMediaViewMounting,
        _ eventHandler: @escaping VoiceWebViewHost.EventHandler
    ) throws -> any VoiceMediaHosting

    @Published private(set) var presentation: LiveVoicePresentation

    var state: LiveVoiceState {
        presentation.state
    }

    private struct StartupMilestones {
        var requestAccepted = false
        var startedValidated = false
        var answerApplied = false
        var peerConnected = false

        var isMediaReady: Bool {
            requestAccepted
                && startedValidated
                && answerApplied
                && peerConnected
        }
    }

    private struct StartupContext {
        let threadID: String
        let generation: UInt64
        let remote: any LiveVoiceRemoteServing
        var milestones = StartupMilestones()
        var answerEnqueued = false
    }

    private struct RemoteTeardownContext {
        let threadID: String
        let generation: UInt64
        let remote: any LiveVoiceRemoteServing
        var startMayHaveBeenSent: Bool
        var requestAccepted: Bool
        var startedValidated: Bool
        var stopEnqueued: Bool
        var requestedCloseSeen: Bool
        var observedAbnormalClose: VoiceFailure?
        var terminalFailure: VoiceFailure?
    }

    private let hostFactory: HostFactory
    private let sleeper: any LiveVoiceSleeping
    private let negotiationTimeout: Duration
    private let stopTimeout: Duration
    private let captionPublishInterval: Duration
    private let speechTail: Duration

    private var generation: UInt64 = 0
    private var host: (any VoiceMediaHosting)?
    private weak var mediaMount: (any VoiceMediaViewMounting)?
    private var startup: StartupContext?
    private var remoteTeardown: RemoteTeardownContext?
    private var startupTask: Task<Void, Never>?
    private var answerApplicationTask: Task<Void, Never>?
    private var negotiationDeadlineTask: Task<Void, Never>?
    private var localMediaStopTask:
        Task<Result<Void, VoiceMediaHostError>, Never>?
    private var remoteStopTask: Task<Void, Never>?

    init(
        hostFactory: @escaping HostFactory,
        sleeper: any LiveVoiceSleeping = ContinuousLiveVoiceSleeper(),
        negotiationTimeout: Duration = .seconds(20),
        stopTimeout: Duration = .seconds(2),
        captionPublishInterval: Duration = .milliseconds(100),
        speechTail: Duration = .milliseconds(300)
    ) {
        self.hostFactory = hostFactory
        self.sleeper = sleeper
        self.negotiationTimeout = negotiationTimeout
        self.stopTimeout = stopTimeout
        self.captionPublishInterval = captionPublishInterval
        self.speechTail = speechTail
        presentation = LiveVoicePresentation(
            state: .unavailable(.notConnected),
            userCaption: nil,
            assistantCaption: nil
        )
    }

    static func live(bundle: Bundle = .main) -> LiveVoiceCoordinator {
        LiveVoiceCoordinator(
            hostFactory: { generation, mount, eventHandler in
                guard let host = VoiceWebViewHost(
                    generation: generation,
                    bundle: bundle,
                    mount: mount,
                    eventHandler: eventHandler,
                    operationsFactory: { VoiceWebViewOperations(webView: $0) },
                    sleep: { try await Task.sleep(for: $0) }
                ) else {
                    throw VoiceMediaHostError.resourceUnavailable
                }
                return host
            }
        )
    }

    func installMediaMount(_ mount: (any VoiceMediaViewMounting)?) {
        mediaMount = mount
    }

    @discardableResult
    func start(
        context: LiveVoiceStartContext,
        remote: any LiveVoiceRemoteServing
    ) -> Bool {
        guard mayEvaluateStartContext else { return false }
        guard context.connectionIsReady else {
            publish(state: .unavailable(.notConnected))
            return false
        }
        guard case .available = context.availability else {
            if case let .unavailable(reason) = context.availability {
                publish(state: .unavailable(reason))
            }
            return false
        }
        guard
            let threadID = context.threadID,
            !threadID.isEmpty,
            !context.isSwitchingThread,
            !context.isSubmittingInput,
            !context.isTurnActive
        else {
            reconcileAvailableIdle()
            return false
        }

        reconcileAvailableIdle()
        guard mayStartFromCurrentState, let mediaMount else { return false }

        generation &+= 1
        let acceptedGeneration = generation
        publish(
            state: .requestingPermission,
            userCaption: nil,
            assistantCaption: nil
        )

        let createdHost: any VoiceMediaHosting
        do {
            createdHost = try hostFactory(
                acceptedGeneration,
                mediaMount,
                { [weak self] event in
                    self?.consumeMediaEvent(event)
                }
            )
        } catch {
            finishFailureWithoutHost(
                message: displayMessage(
                    for: error,
                    fallback: "Voice media resources are unavailable."
                ),
                retryGate: .allowed
            )
            return true
        }

        host = createdHost
        startup = StartupContext(
            threadID: threadID,
            generation: acceptedGeneration,
            remote: remote
        )
        remoteTeardown = RemoteTeardownContext(
            threadID: threadID,
            generation: acceptedGeneration,
            remote: remote,
            startMayHaveBeenSent: false,
            requestAccepted: false,
            startedValidated: false,
            stopEnqueued: false,
            requestedCloseSeen: false,
            observedAbnormalClose: nil,
            terminalFailure: nil
        )

        startupTask = Task { @MainActor [weak self, weak createdHost] in
            guard let self, let createdHost else { return }
            await self.performStartup(
                generation: acceptedGeneration,
                threadID: threadID,
                host: createdHost,
                remote: remote
            )
        }
        return true
    }

    private var mayEvaluateStartContext: Bool {
        switch state {
        case .unavailable, .idle, .failed:
            true
        case .requestingPermission, .connecting, .listening, .speaking, .stopping:
            false
        }
    }

    func consume(
        _ event: CodexRealtimeEvent,
        selectedThreadID: String?
    ) {
        switch event {
        case let .started(threadID, sessionID, version):
            guard ownsActiveThread(
                eventThreadID: threadID,
                selectedThreadID: selectedThreadID
            ) else { return }
            guard version == .v3 else {
                failActiveStartup(
                    message: "Codex reported an incompatible Live Voice protocol version.",
                    retryGate: .reconnectRequired
                )
                return
            }
            guard sessionID == nil || sessionID == selectedThreadID else {
                failActiveStartup(
                    message: "Codex reported an incompatible Live Voice session.",
                    retryGate: .reconnectRequired
                )
                return
            }
            startup?.milestones.startedValidated = true
            remoteTeardown?.startedValidated = true
            enterListeningIfReady()

        case let .sdp(threadID, answerSDP):
            guard ownsActiveThread(
                eventThreadID: threadID,
                selectedThreadID: selectedThreadID
            ), var active = startup, !active.answerEnqueued else { return }
            active.answerEnqueued = true
            startup = active
            enqueueAnswerApplication(
                answerSDP,
                generation: active.generation,
                threadID: active.threadID
            )

        case let .error(threadID, message):
            guard ownsActiveThread(
                eventThreadID: threadID,
                selectedThreadID: selectedThreadID
            ) else { return }
            let retryGate: VoiceRetryGate = isConfigurationIncompatibility(
                message.value
            ) ? .reconnectRequired : .allowed
            failActiveStartup(message: message.value, retryGate: retryGate)

        case let .closed(threadID, reason):
            guard ownsActiveThread(
                eventThreadID: threadID,
                selectedThreadID: selectedThreadID
            ) else { return }
            failActiveStartup(
                message: closeFailureMessage(reason),
                retryGate: .allowed
            )

        case .transcriptDelta, .transcriptDone:
            break
        }
    }

    func consumeProtocolError(threadID: String?, message: String) {
        guard let active = startup else { return }
        guard threadID == nil || threadID == active.threadID else { return }
        failActiveStartup(
            message: message,
            retryGate: .reconnectRequired
        )
    }

    func consumeMediaEvent(_ event: VoiceMediaEvent) {
        switch event {
        case let .captureStarted(eventGeneration):
            guard ownsActiveGeneration(eventGeneration) else { return }
            if state == .requestingPermission {
                publish(state: .connecting)
            }
            scheduleNegotiationDeadlineIfNeeded(
                generation: eventGeneration
            )

        case let .peerState(eventGeneration, peerState):
            guard ownsActiveGeneration(eventGeneration) else { return }
            switch peerState {
            case .connecting:
                if state == .requestingPermission {
                    publish(state: .connecting)
                }
            case .connected:
                startup?.milestones.peerConnected = true
                enterListeningIfReady()
            case .disconnected:
                failActiveStartup(
                    message: "The Live Voice peer disconnected.",
                    retryGate: .allowed
                )
            case .failed:
                failActiveStartup(
                    message: "The Live Voice peer connection failed.",
                    retryGate: .allowed
                )
            case .closed:
                failActiveStartup(
                    message: "The Live Voice peer connection closed.",
                    retryGate: .allowed
                )
            }

        case let .captureStopped(eventGeneration):
            guard ownsActiveGeneration(eventGeneration) else { return }
            failActiveStartup(
                message: "Microphone capture stopped unexpectedly.",
                retryGate: .allowed
            )

        case let .failure(eventGeneration, message):
            guard ownsActiveGeneration(eventGeneration) else { return }
            failActiveStartup(message: message, retryGate: .allowed)

        case let .contentProcessTerminated(eventGeneration):
            guard ownsActiveGeneration(eventGeneration) else { return }
            failActiveStartup(
                message: "The Live Voice media process stopped.",
                retryGate: .allowed
            )
        }
    }

    private var mayStartFromCurrentState: Bool {
        switch state {
        case .idle:
            return host == nil
                && startup == nil
                && remoteTeardown == nil
                && localMediaStopTask == nil
        case let .failed(failure):
            return failure.retryGate == .allowed
                && host == nil
                && startup == nil
                && remoteTeardown == nil
                && localMediaStopTask == nil
        default:
            return false
        }
    }

    private func reconcileAvailableIdle() {
        if case .unavailable = state {
            publish(state: .idle)
        }
    }

    private func performStartup(
        generation: UInt64,
        threadID: String,
        host startupHost: any VoiceMediaHosting,
        remote: any LiveVoiceRemoteServing
    ) async {
        let offerSDP: String
        do {
            offerSDP = try await startupHost.requestOffer()
        } catch {
            guard ownsStartup(
                generation: generation,
                threadID: threadID,
                host: startupHost
            ), !Task.isCancelled else {
                _ = startupHost.stopLocalMedia()
                return
            }
            failActiveStartup(
                message: displayMessage(
                    for: error,
                    fallback: "Microphone capture could not start."
                ),
                retryGate: .allowed
            )
            return
        }

        guard ownsStartup(
            generation: generation,
            threadID: threadID,
            host: startupHost
        ), !Task.isCancelled else {
            _ = startupHost.stopLocalMedia()
            return
        }

        remoteTeardown?.startMayHaveBeenSent = true
        do {
            try await remote.startRealtime(
                threadID: threadID,
                offerSDP: offerSDP
            )
        } catch {
            guard ownsStartup(
                generation: generation,
                threadID: threadID,
                host: startupHost
            ), !Task.isCancelled else {
                startupTask = nil
                return
            }
            startupTask = nil
            failActiveStartup(
                message: displayMessage(
                    for: error,
                    fallback: "Codex could not start Live Voice."
                ),
                retryGate: .allowed
            )
            return
        }

        if remoteTeardown?.generation == generation {
            remoteTeardown?.requestAccepted = true
        }
        guard ownsStartup(
            generation: generation,
            threadID: threadID,
            host: startupHost
        ), !Task.isCancelled else {
            startupTask = nil
            return
        }
        startupTask = nil
        startup?.milestones.requestAccepted = true
        enterListeningIfReady()
    }

    private func enqueueAnswerApplication(
        _ answerSDP: String,
        generation: UInt64,
        threadID: String
    ) {
        guard let answerHost = host else { return }
        answerApplicationTask = Task {
            @MainActor [weak self, weak answerHost] in
            guard let self, let answerHost else { return }
            do {
                try await answerHost.applyAnswer(answerSDP)
            } catch {
                guard self.ownsStartup(
                    generation: generation,
                    threadID: threadID,
                    host: answerHost
                ), !Task.isCancelled else { return }
                self.answerApplicationTask = nil
                self.failActiveStartup(
                    message: self.displayMessage(
                        for: error,
                        fallback: "The Live Voice answer could not be applied."
                    ),
                    retryGate: .allowed
                )
                return
            }
            guard self.ownsStartup(
                generation: generation,
                threadID: threadID,
                host: answerHost
            ), !Task.isCancelled else {
                self.answerApplicationTask = nil
                return
            }
            self.answerApplicationTask = nil
            self.startup?.milestones.answerApplied = true
            self.enterListeningIfReady()
        }
    }

    private func scheduleNegotiationDeadlineIfNeeded(
        generation deadlineGeneration: UInt64
    ) {
        guard negotiationDeadlineTask == nil else { return }
        let duration = negotiationTimeout
        negotiationDeadlineTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await self.sleeper.sleep(for: duration)
            } catch {
                return
            }
            guard
                !Task.isCancelled,
                self.ownsActiveGeneration(deadlineGeneration),
                self.startup?.milestones.isMediaReady == false
            else { return }
            self.negotiationDeadlineTask = nil
            self.failActiveStartup(
                message: "Live Voice negotiation timed out.",
                retryGate: .allowed
            )
        }
    }

    private func enterListeningIfReady() {
        guard startup?.milestones.isMediaReady == true else { return }
        negotiationDeadlineTask?.cancel()
        negotiationDeadlineTask = nil
        publish(state: .listening(muted: false))
    }

    private func failActiveStartup(
        message: String,
        retryGate: VoiceRetryGate
    ) {
        guard let failedStartup = startup else { return }
        let failure = sanitizedFailure(
            message: message,
            retryGate: retryGate
        )
        generation &+= 1
        startup = nil
        answerApplicationTask?.cancel()
        answerApplicationTask = nil
        negotiationDeadlineTask?.cancel()
        negotiationDeadlineTask = nil
        publish(state: .stopping)

        if remoteTeardown?.generation == failedStartup.generation {
            remoteTeardown?.terminalFailure = failure
        }

        let sentStart = remoteTeardown?.generation == failedStartup.generation
            && remoteTeardown?.startMayHaveBeenSent == true
        if !sentStart {
            remoteTeardown = nil
            startupTask?.cancel()
        } else {
            enqueueRemoteStopIfNeeded()
        }

        guard let failedHost = host else {
            if !sentStart {
                publish(state: .failed(failure))
            }
            return
        }
        let hostStopTask = failedHost.stopLocalMedia()
        localMediaStopTask = Task { @MainActor [weak self, weak failedHost] in
            let result = await hostStopTask.value
            guard let self, let failedHost else { return result }
            self.finishLocalMediaStop(
                result,
                host: failedHost,
                generation: failedStartup.generation,
                failure: failure,
                awaitingRemoteTeardown: sentStart
            )
            return result
        }
    }

    private func finishLocalMediaStop(
        _ result: Result<Void, VoiceMediaHostError>,
        host stoppedHost: any VoiceMediaHosting,
        generation failedGeneration: UInt64,
        failure: VoiceFailure,
        awaitingRemoteTeardown: Bool
    ) {
        guard host === stoppedHost else { return }
        stoppedHost.dispose()
        host = nil
        localMediaStopTask = nil
        guard !awaitingRemoteTeardown else { return }

        switch result {
        case .success:
            publish(state: .failed(failure))
        case let .failure(error):
            publish(
                state: .failed(
                    sanitizedFailure(
                        message: displayMessage(
                            for: error,
                            fallback: "Microphone capture did not release."
                        ),
                        retryGate: .allowed
                    )
                )
            )
        }
        if remoteTeardown?.generation == failedGeneration {
            remoteTeardown = nil
        }
    }

    private func enqueueRemoteStopIfNeeded() {
        guard
            var teardown = remoteTeardown,
            teardown.startMayHaveBeenSent,
            !teardown.stopEnqueued
        else { return }
        teardown.stopEnqueued = true
        remoteTeardown = teardown
        remoteStopTask = Task { @MainActor [weak self] in
            _ = try? await teardown.remote.stopRealtime(
                threadID: teardown.threadID
            )
            guard
                let self,
                self.remoteTeardown?.generation == teardown.generation
            else { return }
            self.remoteStopTask = nil
        }
    }

    private func finishFailureWithoutHost(
        message: String,
        retryGate: VoiceRetryGate
    ) {
        generation &+= 1
        startup = nil
        remoteTeardown = nil
        publish(
            state: .failed(
                sanitizedFailure(
                    message: message,
                    retryGate: retryGate
                )
            )
        )
    }

    private func ownsActiveThread(
        eventThreadID: String,
        selectedThreadID: String?
    ) -> Bool {
        guard let startup else { return false }
        return startup.threadID == eventThreadID
            && selectedThreadID == startup.threadID
    }

    private func ownsActiveGeneration(_ eventGeneration: UInt64) -> Bool {
        guard let startup else { return false }
        return startup.generation == eventGeneration
            && host?.generation == eventGeneration
    }

    private func ownsStartup(
        generation: UInt64,
        threadID: String,
        host expectedHost: any VoiceMediaHosting
    ) -> Bool {
        guard let startup, let host else { return false }
        return startup.generation == generation
            && startup.threadID == threadID
            && host === expectedHost
            && host.generation == generation
    }

    private func sanitizedFailure(
        message: String,
        retryGate: VoiceRetryGate
    ) -> VoiceFailure {
        let bounded = RealtimeLimits.sanitizedDisplayText(
            message,
            byteLimit: RealtimeLimits.errorBytes,
            truncationMarker: "…"
        )
        return VoiceFailure(
            message: bounded.value.isEmpty
                ? "Live Voice failed."
                : bounded.value,
            retryGate: retryGate
        )
    }

    private func displayMessage(
        for error: any Error,
        fallback: String
    ) -> String {
        if let localized = error as? any LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return description
        }
        return fallback
    }

    private func isConfigurationIncompatibility(_ message: String) -> Bool {
        let normalized = message.lowercased()
        return normalized.contains("configured voice")
            || normalized.contains("configured mode")
            || normalized.contains("nonconversational")
    }

    private func closeFailureMessage(_ reason: RealtimeCloseReason) -> String {
        switch reason {
        case .requested:
            "Live Voice closed unexpectedly."
        case .transportClosed:
            "The Live Voice transport closed."
        case .error:
            "Codex closed Live Voice because of an error."
        case .other:
            "Codex closed Live Voice unexpectedly."
        }
    }

    private func publish(
        state: LiveVoiceState,
        userCaption: LiveVoiceCaption? = nil,
        assistantCaption: LiveVoiceCaption? = nil
    ) {
        presentation = LiveVoicePresentation(
            state: state,
            userCaption: userCaption,
            assistantCaption: assistantCaption
        )
    }
}
