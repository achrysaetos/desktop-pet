import Combine
import Foundation

enum LiveVoiceStartPolicy {
    static func mayEvaluateContext(in state: LiveVoiceState) -> Bool {
        switch state {
        case .unavailable, .idle, .failed:
            true
        case .requestingPermission, .connecting, .listening, .speaking, .stopping:
            false
        }
    }
}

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

    private struct RemoteTeardownContext: Sendable {
        let threadID: String
        let generation: UInt64
        let remote: any LiveVoiceRemoteServing
        var startMayHaveBeenSent: Bool
        var requestAccepted: Bool
        var startedValidated: Bool
        var stopEnqueued: Bool
        var requestedCloseSeen: Bool
        var observedAbnormalClose: VoiceFailure?
        var nonCloseFailure: VoiceFailure?
        var terminalFailure: VoiceFailure?
        var requiredRetryGate: VoiceRetryGate

        mutating func retainObservedAbnormalClose(_ failure: VoiceFailure) {
            observedAbnormalClose = failure
            retainRetryRequirement(from: failure)
        }

        mutating func retainNonCloseFailure(_ failure: VoiceFailure) {
            nonCloseFailure = failure
            retainRetryRequirement(from: failure)
        }

        mutating func retainTerminalFailure(_ failure: VoiceFailure) {
            terminalFailure = failure
            retainRetryRequirement(from: failure)
        }

        mutating func retainRetryRequirement(from failure: VoiceFailure) {
            if failure.retryGate == .reconnectRequired {
                requiredRetryGate = .reconnectRequired
            }
        }
    }

    private struct TaskOwner: Equatable {
        let generation: UInt64
        let sequence: UInt64
    }

    private struct CaptionAccumulator {
        var text = ""
        var wasTruncated = false
        var revision: UInt64 = 0
        var isFinal = false

        mutating func append(_ fragment: BoundedRealtimeText) {
            if isFinal {
                text = ""
                wasTruncated = false
                isFinal = false
            }
            guard !wasTruncated else { return }

            let boundedFragment = Self.bounded(fragment)
            let combined = text + boundedFragment.value
            let boundedCombined = RealtimeLimits.sanitizedDisplayText(
                combined,
                byteLimit: RealtimeLimits.captionBytes,
                truncationMarker: "…"
            )
            text = boundedCombined.value
            wasTruncated = boundedFragment.wasTruncated
                || boundedCombined.wasTruncated
            if wasTruncated, !text.hasSuffix("…") {
                text = Self.addTruncationMarker(to: text)
            }
            revision &+= 1
        }

        mutating func replace(with final: BoundedRealtimeText) {
            let boundedFinal = Self.bounded(final)
            text = boundedFinal.value
            wasTruncated = boundedFinal.wasTruncated
            if wasTruncated, !text.hasSuffix("…") {
                text = Self.addTruncationMarker(to: text)
            }
            isFinal = true
            revision &+= 1
        }

        mutating func clear() {
            guard !text.isEmpty || wasTruncated || isFinal else { return }
            text = ""
            wasTruncated = false
            isFinal = false
            revision &+= 1
        }

        func caption(role: RealtimeTranscriptRole) -> LiveVoiceCaption? {
            guard !text.isEmpty else { return nil }
            return LiveVoiceCaption(
                role: role,
                text: text,
                isFinal: isFinal,
                wasTruncated: wasTruncated,
                revision: revision
            )
        }

        private static func bounded(
            _ source: BoundedRealtimeText
        ) -> BoundedRealtimeText {
            let sanitized = RealtimeLimits.sanitizedDisplayText(
                source.value,
                byteLimit: RealtimeLimits.captionBytes,
                truncationMarker: "…"
            )
            return BoundedRealtimeText(
                value: sanitized.value,
                wasTruncated: source.wasTruncated || sanitized.wasTruncated
            )
        }

        private static func addTruncationMarker(to value: String) -> String {
            let marker = "…"
            return RealtimeLimits.utf8Prefix(
                value,
                byteLimit: RealtimeLimits.captionBytes - marker.utf8.count
            ) + marker
        }
    }

    private enum AsyncResult<Value> {
        case success(Value)
        case failure(any Error)
    }

    private struct RemoteStartEffect {
        let threadID: String
        let offerSDP: String
        let remote: any LiveVoiceRemoteServing
    }

    private final class HostTeardown: @unchecked Sendable {
        private let host: any VoiceMediaHosting
        @MainActor
        private var localMediaStopTask:
            Task<Result<Void, VoiceMediaHostError>, Never>?
        @MainActor
        private var terminalTask: Task<Void, Never>?

        init(host: any VoiceMediaHosting) {
            self.host = host
        }

        @MainActor
        func stopLocalMedia()
            -> Task<Result<Void, VoiceMediaHostError>, Never>
        {
            if let localMediaStopTask {
                return localMediaStopTask
            }
            let task = host.stopLocalMedia()
            localMediaStopTask = task
            return task
        }

        @MainActor
        func dispose() {
            host.dispose()
        }

        @MainActor
        func closeAndDispose() -> Task<Void, Never> {
            if let terminalTask {
                return terminalTask
            }
            let closeTask = host.closeTransport()
            let task = Task { @MainActor [host] in
                await closeTask.value
                host.dispose()
            }
            terminalTask = task
            return task
        }

        @MainActor
        func beginOutlivingTeardown() {
            let stopTask = stopLocalMedia()
            guard terminalTask == nil else { return }
            terminalTask = Task { @MainActor [host] in
                _ = await stopTask.value
                await host.closeTransport().value
                host.dispose()
            }
        }
    }

    @MainActor
    private final class TeardownBarrier {
        private var isSettled = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            if isSettled { return }
            await withCheckedContinuation { continuation in
                if isSettled {
                    continuation.resume()
                } else {
                    waiters.append(continuation)
                }
            }
        }

        func settle() {
            guard !isSettled else { return }
            isSettled = true
            let continuations = waiters
            waiters.removeAll()
            for continuation in continuations {
                continuation.resume()
            }
        }

        var settled: Bool {
            isSettled
        }
    }

    private let hostFactory: HostFactory
    private let sleeper: any LiveVoiceSleeping
    private let negotiationTimeout: Duration
    private let stopTimeout: Duration
    private let captionPublishInterval: Duration
    private let speechTail: Duration

    private var generation: UInt64 = 0
    private var nextTaskSequence: UInt64 = 0
    private var host: (any VoiceMediaHosting)?
    private var hostTeardown: HostTeardown?
    private weak var mediaMount: (any VoiceMediaViewMounting)?
    private var startup: StartupContext?
    private var remoteTeardown: RemoteTeardownContext?
    private var startupTask: Task<Void, Never>?
    private var startupTaskOwner: TaskOwner?
    private var answerApplicationTask: Task<Void, Never>?
    private var answerApplicationOwner: TaskOwner?
    private var negotiationDeadlineTask: Task<Void, Never>?
    private var negotiationDeadlineOwner: TaskOwner?
    private var localMediaStopTask:
        Task<Result<Void, VoiceMediaHostError>, Never>?
    private var remoteStopTask: Task<Void, Never>?
    private var remoteDeadlineTask: Task<Void, Never>?
    private var remoteDeadlineOwner: TaskOwner?
    private var remoteDeadlineDuration: Duration?
    private var terminalTeardownTask: Task<Void, Never>?
    private var terminalTeardownOwner: TaskOwner?
    private var localBarrier: TeardownBarrier?
    private var remoteBarrier: TeardownBarrier?
    private var terminalHostDisposalBarrier: TeardownBarrier?
    private var explicitEndFailure: VoiceFailure?
    private var localTeardownFailure: VoiceFailure?
    private var resetAvailability: LiveVoiceAvailability?
    private var userCaption = CaptionAccumulator()
    private var assistantCaption = CaptionAccumulator()
    private var captionPublicationTask: Task<Void, Never>?
    private var captionPublicationOwner: TaskOwner?
    private var speakingTailTask: Task<Void, Never>?
    private var speakingTailOwner: TaskOwner?
    private var muteTask: Task<Void, Never>?
    private var muteTaskOwner: TaskOwner?
    private var pendingMutedValue: Bool?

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

    deinit {
        startupTask?.cancel()
        answerApplicationTask?.cancel()
        negotiationDeadlineTask?.cancel()
        remoteDeadlineTask?.cancel()
        captionPublicationTask?.cancel()
        speakingTailTask?.cancel()
        muteTask?.cancel()
        localMediaStopTask?.cancel()
        let disposingHost = hostTeardown
        let remoteSnapshot = remoteTeardown
        Task { @MainActor in
            disposingHost?.beginOutlivingTeardown()
            guard
                let remoteSnapshot,
                remoteSnapshot.startMayHaveBeenSent,
                !remoteSnapshot.stopEnqueued
            else { return }
            Task {
                _ = try? await remoteSnapshot.remote.stopRealtime(
                    threadID: remoteSnapshot.threadID
                )
            }
        }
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
    func toggleMute() -> Bool {
        switch state {
        case let .listening(muted), let .speaking(muted):
            setMuted(!muted)
        default:
            false
        }
    }

    @discardableResult
    func setMuted(_ muted: Bool) -> Bool {
        let currentMuted: Bool
        switch state {
        case let .listening(value), let .speaking(value):
            currentMuted = value
        default:
            return false
        }
        guard
            currentMuted != muted,
            muteTask == nil,
            let active = startup,
            let muteHost = host,
            muteHost.generation == active.generation
        else { return false }

        let owner = makeTaskOwner(generation: active.generation)
        muteTaskOwner = owner
        pendingMutedValue = muted
        muteTask = Task { @MainActor [weak self, weak muteHost] in
            let result = await Self.applyMute(muted, to: muteHost)
            self?.reduceMuteResult(
                result,
                muted: muted,
                generation: active.generation,
                threadID: active.threadID,
                host: muteHost,
                owner: owner
            )
        }
        return true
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

        resetTransientPresentation()
        localBarrier = nil
        remoteBarrier = nil
        terminalHostDisposalBarrier = nil
        explicitEndFailure = nil
        localTeardownFailure = nil
        resetAvailability = nil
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
        let createdHostTeardown = HostTeardown(host: createdHost)
        hostTeardown = createdHostTeardown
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
            nonCloseFailure: nil,
            terminalFailure: nil,
            requiredRetryGate: .allowed
        )

        let owner = makeTaskOwner(generation: acceptedGeneration)
        startupTaskOwner = owner
        startupTask = Task {
            @MainActor [weak self, weak createdHost, createdHostTeardown] in
            let offerResult = await Self.requestOffer(from: createdHost)
            guard let remoteStart = self?.reduceOfferResult(
                offerResult,
                generation: acceptedGeneration,
                threadID: threadID,
                host: createdHost,
                teardown: createdHostTeardown,
                owner: owner,
                remote: remote
            ) else { return }
            let startResult = await Self.startRemote(remoteStart)
            self?.reduceRemoteStartResult(
                startResult,
                generation: acceptedGeneration,
                threadID: threadID,
                host: createdHost,
                owner: owner
            )
        }
        return true
    }

    func end(reason: LiveVoiceEndReason) {
        beginAuthoritativeTeardown(
            reason: reason,
            resetAvailability: nil
        )
    }

    func waitForLocalMediaStop() async {
        let barrier = localBarrier
        await barrier?.wait()
    }

    func waitForRemoteTeardown() async {
        let barrier = remoteBarrier
        await barrier?.wait()
    }

    func waitForTerminalHostDisposal() async {
        let barrier = terminalHostDisposalBarrier
        await barrier?.wait()
    }

    func connectionDidReset(availability: LiveVoiceAvailability) {
        if ownsTeardownResources {
            beginAuthoritativeTeardown(
                reason: .disconnect,
                resetAvailability: availability
            )
            settleRemoteAfterConnectionReset()
            return
        }

        resetTransientPresentation()
        switch availability {
        case .available:
            publish(state: .idle)
        case let .unavailable(reason):
            publish(state: .unavailable(reason))
        }
    }

    private var mayEvaluateStartContext: Bool {
        LiveVoiceStartPolicy.mayEvaluateContext(in: state)
    }

    private var ownsTeardownResources: Bool {
        startup != nil
            || host != nil
            || remoteTeardown != nil
            || localMediaStopTask != nil
            || terminalTeardownTask != nil
            || state == .stopping
    }

    func consume(
        _ event: CodexRealtimeEvent,
        selectedThreadID: String?
    ) {
        switch event {
        case let .started(threadID, sessionID, version):
            let ownsActive = ownsActiveThread(
                eventThreadID: threadID,
                selectedThreadID: selectedThreadID
            )
            let ownsRetained = ownsRetainedThread(threadID)
            guard ownsActive || ownsRetained else { return }
            guard version == .v3 else {
                recordRemoteErrorAndTeardown(
                    message: "Codex reported an incompatible Live Voice protocol version.",
                    retryGate: .reconnectRequired
                )
                return
            }
            guard sessionID == nil || sessionID == threadID else {
                recordRemoteErrorAndTeardown(
                    message: "Codex reported an incompatible Live Voice session.",
                    retryGate: .reconnectRequired
                )
                return
            }
            if ownsActive {
                startup?.milestones.startedValidated = true
                enterListeningIfReady()
            }
            if remoteTeardown?.threadID == threadID {
                remoteTeardown?.startedValidated = true
                promoteRemoteDeadlineIfNeeded()
            }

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
            guard
                ownsActiveThread(
                    eventThreadID: threadID,
                    selectedThreadID: selectedThreadID
                ) || ownsRetainedThread(threadID)
            else { return }
            let retryGate: VoiceRetryGate = isConfigurationIncompatibility(
                message.value
            ) ? .reconnectRequired : .allowed
            recordRemoteErrorAndTeardown(
                message: message.value,
                retryGate: retryGate
            )

        case let .closed(threadID, reason):
            guard ownsRetainedThread(threadID) else { return }
            reduceRemoteClose(reason, threadID: threadID)

        case let .transcriptDelta(threadID, role, delta):
            guard acceptsTranscript(
                threadID: threadID,
                selectedThreadID: selectedThreadID
            ) else { return }
            reduceTranscriptDelta(delta, role: role)

        case let .transcriptDone(threadID, role, text):
            guard acceptsTranscript(
                threadID: threadID,
                selectedThreadID: selectedThreadID
            ) else { return }
            reduceTranscriptDone(text, role: role)
        }
    }

    func consumeProtocolError(threadID: String?, message: String) {
        guard
            let ownedThread = startup?.threadID ?? remoteTeardown?.threadID,
            threadID == nil || threadID == ownedThread
        else { return }
        recordRemoteErrorAndTeardown(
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

    private func acceptsTranscript(
        threadID: String,
        selectedThreadID: String?
    ) -> Bool {
        guard
            state.isTranscriptActive,
            ownsActiveThread(
                eventThreadID: threadID,
                selectedThreadID: selectedThreadID
            )
        else { return false }
        return true
    }

    private func reduceTranscriptDelta(
        _ delta: BoundedRealtimeText,
        role: RealtimeTranscriptRole
    ) {
        switch role {
        case .user:
            userCaption.append(delta)
        case .assistant:
            assistantCaption.append(delta)
            cancelSpeakingTailTask()
            if case let .listening(muted) = state {
                publishPreservingCaptions(state: .speaking(muted: muted))
            }
        }
        scheduleCaptionPublicationIfNeeded()
    }

    private func reduceTranscriptDone(
        _ text: BoundedRealtimeText,
        role: RealtimeTranscriptRole
    ) {
        cancelCaptionPublicationTask()
        var stateToPublish = state
        switch role {
        case .user:
            userCaption.replace(with: text)
        case .assistant:
            assistantCaption.replace(with: text)
            if case let .listening(muted) = stateToPublish {
                stateToPublish = .speaking(muted: muted)
            }
            scheduleSpeakingTail()
        }
        publishAccumulatedCaptions(state: stateToPublish)
    }

    private func scheduleCaptionPublicationIfNeeded() {
        guard
            captionPublicationTask == nil,
            let active = startup
        else { return }
        let owner = makeTaskOwner(generation: active.generation)
        let publicationSleeper = sleeper
        let interval = captionPublishInterval
        captionPublicationOwner = owner
        captionPublicationTask = Task {
            @MainActor [weak self, publicationSleeper] in
            let shouldPublish: Bool
            do {
                try await publicationSleeper.sleep(for: interval)
                shouldPublish = true
            } catch {
                shouldPublish = false
            }
            guard let self else { return }
            guard self.clearCaptionPublicationTask(ifOwnedBy: owner) else {
                return
            }
            guard
                shouldPublish,
                !Task.isCancelled,
                self.ownsActiveGeneration(owner.generation),
                self.state.isTranscriptActive
            else { return }
            self.publishAccumulatedCaptions(state: self.state)
        }
    }

    private func scheduleSpeakingTail() {
        cancelSpeakingTailTask()
        guard let active = startup else { return }
        let owner = makeTaskOwner(generation: active.generation)
        let tailSleeper = sleeper
        let duration = speechTail
        speakingTailOwner = owner
        speakingTailTask = Task { @MainActor [weak self, tailSleeper] in
            let didExpire: Bool
            do {
                try await tailSleeper.sleep(for: duration)
                didExpire = true
            } catch {
                didExpire = false
            }
            guard let self else { return }
            guard self.clearSpeakingTailTask(ifOwnedBy: owner) else {
                return
            }
            guard
                didExpire,
                !Task.isCancelled,
                self.ownsActiveGeneration(owner.generation),
                case let .speaking(muted) = self.state
            else { return }
            self.publishPreservingCaptions(
                state: .listening(muted: muted)
            )
        }
    }

    private static func applyMute(
        _ muted: Bool,
        to muteHost: (any VoiceMediaHosting)?
    ) async -> AsyncResult<Void> {
        guard let muteHost else {
            return .failure(VoiceMediaHostError.resourceUnavailable)
        }
        do {
            try await muteHost.setMuted(muted)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func reduceMuteResult(
        _ result: AsyncResult<Void>,
        muted: Bool,
        generation: UInt64,
        threadID: String,
        host muteHost: (any VoiceMediaHosting)?,
        owner: TaskOwner
    ) {
        guard let muteHost else {
            clearMuteTask(ifOwnedBy: owner)
            return
        }
        guard
            muteTaskOwner == owner,
            pendingMutedValue == muted,
            ownsStartup(
                generation: generation,
                threadID: threadID,
                host: muteHost
            ),
            !Task.isCancelled
        else {
            clearMuteTask(ifOwnedBy: owner)
            return
        }
        clearMuteTask(ifOwnedBy: owner)

        switch result {
        case .success:
            switch state {
            case .listening:
                publishPreservingCaptions(
                    state: .listening(muted: muted)
                )
            case .speaking:
                publishPreservingCaptions(
                    state: .speaking(muted: muted)
                )
            default:
                break
            }
        case let .failure(error):
            failActiveStartup(
                message: displayMessage(
                    for: error,
                    fallback: "The microphone mute state could not be changed."
                ),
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

    private static func requestOffer(
        from startupHost: (any VoiceMediaHosting)?
    ) async -> AsyncResult<String> {
        guard let startupHost else {
            return .failure(VoiceMediaHostError.resourceUnavailable)
        }
        do {
            return .success(try await startupHost.requestOffer())
        } catch {
            return .failure(error)
        }
    }

    private func reduceOfferResult(
        _ result: AsyncResult<String>,
        generation: UInt64,
        threadID: String,
        host startupHost: (any VoiceMediaHosting)?,
        teardown: HostTeardown,
        owner: TaskOwner,
        remote: any LiveVoiceRemoteServing
    ) -> RemoteStartEffect? {
        guard let startupHost else {
            clearStartupTask(ifOwnedBy: owner)
            return nil
        }
        switch result {
        case let .failure(error):
            if remoteTeardown?.generation == generation, state == .stopping {
                remoteTeardown?.retainTerminalFailure(
                    sanitizedFailure(
                        message: displayMessage(
                            for: error,
                            fallback: "Codex could not start Live Voice."
                        ),
                        retryGate: .allowed
                    )
                )
            }
            guard ownsStartup(
                generation: generation,
                threadID: threadID,
                host: startupHost
            ), !Task.isCancelled else {
                _ = teardown.stopLocalMedia()
                clearStartupTask(ifOwnedBy: owner)
                return nil
            }
            clearStartupTask(ifOwnedBy: owner)
            failActiveStartup(
                message: displayMessage(
                    for: error,
                    fallback: "Microphone capture could not start."
                ),
                retryGate: .allowed
            )
            return nil
        case let .success(offerSDP):
            guard ownsStartup(
                generation: generation,
                threadID: threadID,
                host: startupHost
            ), !Task.isCancelled else {
                _ = teardown.stopLocalMedia()
                clearStartupTask(ifOwnedBy: owner)
                return nil
            }
            remoteTeardown?.startMayHaveBeenSent = true
            return RemoteStartEffect(
                threadID: threadID,
                offerSDP: offerSDP,
                remote: remote
            )
        }
    }

    private static func startRemote(
        _ effect: RemoteStartEffect
    ) async -> AsyncResult<Void> {
        do {
            try await effect.remote.startRealtime(
                threadID: effect.threadID,
                offerSDP: effect.offerSDP
            )
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func reduceRemoteStartResult(
        _ result: AsyncResult<Void>,
        generation: UInt64,
        threadID: String,
        host startupHost: (any VoiceMediaHosting)?,
        owner: TaskOwner
    ) {
        guard let startupHost else {
            clearStartupTask(ifOwnedBy: owner)
            return
        }
        switch result {
        case let .failure(error):
            if retainedRemoteIsMutable(generation: generation) {
                remoteTeardown?.retainNonCloseFailure(
                    sanitizedFailure(
                        message: displayMessage(
                            for: error,
                            fallback: "Codex could not start Live Voice."
                        ),
                        retryGate: .allowed
                    )
                )
            }
            guard ownsStartup(
                generation: generation,
                threadID: threadID,
                host: startupHost
            ), !Task.isCancelled else {
                clearStartupTask(ifOwnedBy: owner)
                return
            }
            clearStartupTask(ifOwnedBy: owner)
            failActiveStartup(
                message: displayMessage(
                    for: error,
                    fallback: "Codex could not start Live Voice."
                ),
                retryGate: .allowed
            )
        case .success:
            if retainedRemoteIsMutable(generation: generation) {
                remoteTeardown?.requestAccepted = true
                promoteRemoteDeadlineIfNeeded()
            }
            guard ownsStartup(
                generation: generation,
                threadID: threadID,
                host: startupHost
            ), !Task.isCancelled else {
                clearStartupTask(ifOwnedBy: owner)
                return
            }
            clearStartupTask(ifOwnedBy: owner)
            startup?.milestones.requestAccepted = true
            enterListeningIfReady()
        }
    }

    private func enqueueAnswerApplication(
        _ answerSDP: String,
        generation: UInt64,
        threadID: String
    ) {
        guard let answerHost = host else { return }
        let owner = makeTaskOwner(generation: generation)
        answerApplicationOwner = owner
        answerApplicationTask = Task {
            @MainActor [weak self, weak answerHost] in
            let result = await Self.applyAnswer(
                answerSDP,
                to: answerHost
            )
            self?.reduceAnswerResult(
                result,
                generation: generation,
                threadID: threadID,
                host: answerHost,
                owner: owner
            )
        }
    }

    private static func applyAnswer(
        _ answerSDP: String,
        to answerHost: (any VoiceMediaHosting)?
    ) async -> AsyncResult<Void> {
        guard let answerHost else {
            return .failure(VoiceMediaHostError.resourceUnavailable)
        }
        do {
            try await answerHost.applyAnswer(answerSDP)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    private func reduceAnswerResult(
        _ result: AsyncResult<Void>,
        generation: UInt64,
        threadID: String,
        host answerHost: (any VoiceMediaHosting)?,
        owner: TaskOwner
    ) {
        guard let answerHost else {
            clearAnswerApplicationTask(ifOwnedBy: owner)
            return
        }
        switch result {
        case let .failure(error):
            guard ownsStartup(
                generation: generation,
                threadID: threadID,
                host: answerHost
            ), !Task.isCancelled else {
                clearAnswerApplicationTask(ifOwnedBy: owner)
                return
            }
            clearAnswerApplicationTask(ifOwnedBy: owner)
            failActiveStartup(
                message: displayMessage(
                    for: error,
                    fallback: "The Live Voice answer could not be applied."
                ),
                retryGate: .allowed
            )
        case .success:
            guard ownsStartup(
                generation: generation,
                threadID: threadID,
                host: answerHost
            ), !Task.isCancelled else {
                clearAnswerApplicationTask(ifOwnedBy: owner)
                return
            }
            clearAnswerApplicationTask(ifOwnedBy: owner)
            startup?.milestones.answerApplied = true
            enterListeningIfReady()
        }
    }

    private func scheduleNegotiationDeadlineIfNeeded(
        generation deadlineGeneration: UInt64
    ) {
        guard
            negotiationDeadlineTask == nil,
            let startup,
            startup.generation == deadlineGeneration,
            !startup.milestones.isMediaReady,
            state == .requestingPermission || state == .connecting
        else { return }
        let duration = negotiationTimeout
        let deadlineSleeper = sleeper
        let owner = makeTaskOwner(generation: deadlineGeneration)
        negotiationDeadlineOwner = owner
        negotiationDeadlineTask = Task {
            @MainActor [weak self, deadlineSleeper] in
            let didReachDeadline: Bool
            do {
                try await deadlineSleeper.sleep(for: duration)
                didReachDeadline = true
            } catch {
                didReachDeadline = false
            }
            guard let self else { return }
            guard self.clearNegotiationDeadlineTask(ifOwnedBy: owner) else {
                return
            }
            if
                didReachDeadline,
                !Task.isCancelled,
                self.state == .stopping,
                self.remoteTeardown?.generation == deadlineGeneration
            {
                self.reduceRemoteDeadline(generation: deadlineGeneration)
                return
            }
            guard
                didReachDeadline,
                !Task.isCancelled,
                self.ownsActiveGeneration(deadlineGeneration),
                self.startup?.milestones.isMediaReady == false
            else { return }
            self.failActiveStartup(
                message: "Live Voice negotiation timed out.",
                retryGate: .allowed,
                originalNegotiationDeadlineExpired: true
            )
        }
    }

    private func enterListeningIfReady() {
        guard
            startup?.milestones.isMediaReady == true,
            state == .requestingPermission || state == .connecting
        else { return }
        cancelNegotiationDeadlineTask()
        publish(state: .listening(muted: false))
    }

    private func failActiveStartup(
        message: String,
        retryGate: VoiceRetryGate,
        originalNegotiationDeadlineExpired: Bool = false
    ) {
        let failure = sanitizedFailure(
            message: message,
            retryGate: retryGate
        )
        beginAuthoritativeTeardown(
            reason: .failure(failure),
            resetAvailability: nil,
            originalNegotiationDeadlineExpired:
                originalNegotiationDeadlineExpired
        )
    }

    private func beginAuthoritativeTeardown(
        reason: LiveVoiceEndReason,
        resetAvailability requestedResetAvailability: LiveVoiceAvailability?,
        originalNegotiationDeadlineExpired: Bool = false
    ) {
        if let requestedResetAvailability {
            resetAvailability = requestedResetAvailability
        }
        if case let .failure(failure) = reason {
            if explicitEndFailure == nil {
                explicitEndFailure = failure
            }
            remoteTeardown?.retainRetryRequirement(from: failure)
        }

        guard state != .stopping else { return }
        guard startup != nil || host != nil || remoteTeardown != nil else {
            return
        }

        let teardownGeneration = startup?.generation
            ?? remoteTeardown?.generation
            ?? host?.generation
            ?? generation
        let expiredUnacceptedRemoteStart =
            originalNegotiationDeadlineExpired
                && remoteTeardown?.generation == teardownGeneration
                && remoteTeardown?.startMayHaveBeenSent == true
                && remoteTeardown?.requestAccepted == false
                && remoteTeardown?.startedValidated == false
        let retainsCaptureDeadline =
            !expiredUnacceptedRemoteStart
                && remoteTeardown?.generation == teardownGeneration
                && remoteTeardown?.startMayHaveBeenSent == true
                && remoteTeardown?.requestAccepted == false
                && remoteTeardown?.startedValidated == false
                && negotiationDeadlineTask != nil

        resetTransientPresentation()
        generation &+= 1
        startup = nil
        cancelStartupTask()
        cancelAnswerApplicationTask()
        if !retainsCaptureDeadline {
            cancelNegotiationDeadlineTask()
        }
        cancelRemoteDeadlineTask()
        publish(
            state: .stopping,
            userCaption: nil,
            assistantCaption: nil
        )

        localBarrier = TeardownBarrier()
        remoteBarrier = TeardownBarrier()
        terminalHostDisposalBarrier = TeardownBarrier()

        let mayHaveSentStart =
            remoteTeardown?.generation == teardownGeneration
                && remoteTeardown?.startMayHaveBeenSent == true
        if !mayHaveSentStart {
            remoteTeardown = nil
        }

        if
            let stoppingHost = host,
            let stoppingHostTeardown = hostTeardown
        {
            let hostStopTask = stoppingHostTeardown.stopLocalMedia()
            localMediaStopTask = Task {
                @MainActor [
                    weak self,
                    weak stoppingHost,
                    stoppingHostTeardown
                ] in
                let result = await hostStopTask.value
                guard let self, let stoppingHost else { return result }
                self.finishLocalMediaStop(
                    result,
                    host: stoppingHost,
                    teardown: stoppingHostTeardown,
                    generation: teardownGeneration
                )
                return result
            }
        } else {
            localBarrier?.settle()
        }

        guard mayHaveSentStart else {
            remoteBarrier?.settle()
            finishTeardownIfReady(generation: teardownGeneration)
            return
        }

        if requestedResetAvailability == nil {
            enqueueRemoteStopIfNeeded()
            if expiredUnacceptedRemoteStart {
                reduceRemoteDeadline(generation: teardownGeneration)
            } else if
                remoteTeardown?.requestAccepted == true
                    || remoteTeardown?.startedValidated == true
            {
                cancelNegotiationDeadlineTask()
                scheduleRemoteDeadline(
                    duration: stopTimeout,
                    generation: teardownGeneration
                )
            } else if negotiationDeadlineTask == nil {
                scheduleRemoteDeadline(
                    duration: negotiationTimeout,
                    generation: teardownGeneration
                )
            }
        }
        finishTeardownIfReady(generation: teardownGeneration)
    }

    private func finishLocalMediaStop(
        _ result: Result<Void, VoiceMediaHostError>,
        host stoppedHost: any VoiceMediaHosting,
        teardown stoppedHostTeardown: HostTeardown,
        generation stoppedGeneration: UInt64
    ) {
        guard
            host === stoppedHost,
            hostTeardown === stoppedHostTeardown
        else { return }
        localMediaStopTask = nil
        localBarrier?.settle()

        if case let .failure(error) = result {
            localTeardownFailure = sanitizedFailure(
                message: displayMessage(
                    for: error,
                    fallback: "Microphone capture did not release."
                ),
                retryGate: .allowed
            )
            stoppedHostTeardown.dispose()
            host = nil
            hostTeardown = nil
        }

        finishTeardownIfReady(generation: stoppedGeneration)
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
            let result: AsyncResult<Void>
            do {
                try await teardown.remote.stopRealtime(
                    threadID: teardown.threadID
                )
                result = .success(())
            } catch {
                result = .failure(error)
            }
            guard
                let self,
                self.remoteTeardown?.generation == teardown.generation
            else { return }
            self.remoteStopTask = nil
            if
                case let .failure(error) = result,
                self.retainedRemoteIsMutable(
                    generation: teardown.generation
                ),
                self.remoteTeardown?.requestedCloseSeen == false,
                self.remoteTeardown?.observedAbnormalClose == nil
            {
                self.remoteTeardown?.retainTerminalFailure(
                    self.sanitizedFailure(
                        message: self.displayMessage(
                            for: error,
                            fallback: "Codex could not stop Live Voice."
                        ),
                        retryGate: .allowed
                    )
                )
            }
        }
    }

    private func recordRemoteErrorAndTeardown(
        message: String,
        retryGate: VoiceRetryGate
    ) {
        let failure = sanitizedFailure(
            message: message,
            retryGate: retryGate
        )
        guard remoteBarrier?.settled != true else { return }
        remoteTeardown?.retainNonCloseFailure(failure)
        if state != .stopping {
            beginAuthoritativeTeardown(
                reason: .failure(failure),
                resetAvailability: nil
            )
        }
    }

    private func reduceRemoteClose(
        _ reason: RealtimeCloseReason,
        threadID: String
    ) {
        guard
            var teardown = remoteTeardown,
            teardown.threadID == threadID,
            remoteBarrier?.settled != true
        else { return }
        let wasSolicited = teardown.stopEnqueued

        switch reason {
        case .requested:
            if wasSolicited {
                teardown.requestedCloseSeen = true
                if teardown.observedAbnormalClose == nil {
                    teardown.terminalFailure = nil
                }
                remoteTeardown = teardown
                settleRemoteBarrier(generation: teardown.generation)
                return
            }

            let failure = sanitizedFailure(
                message: "Live Voice closed unexpectedly.",
                retryGate: .allowed
            )
            teardown.retainObservedAbnormalClose(failure)
            remoteTeardown = teardown
            if state != .stopping {
                beginAuthoritativeTeardown(
                    reason: .failure(failure),
                    resetAvailability: nil
                )
            }

        case .transportClosed:
            if wasSolicited {
                return
            }
            let failure = sanitizedFailure(
                message: "The Live Voice transport closed unexpectedly.",
                retryGate: .allowed
            )
            teardown.retainObservedAbnormalClose(failure)
            remoteTeardown = teardown
            if state != .stopping {
                beginAuthoritativeTeardown(
                    reason: .failure(failure),
                    resetAvailability: nil
                )
            }

        case .error, .other:
            let failure = sanitizedFailure(
                message: closeFailureMessage(reason),
                retryGate: .allowed
            )
            teardown.retainObservedAbnormalClose(failure)
            remoteTeardown = teardown
            if state != .stopping {
                beginAuthoritativeTeardown(
                    reason: .failure(failure),
                    resetAvailability: nil
                )
            }
        }
    }

    private func promoteRemoteDeadlineIfNeeded() {
        guard
            state == .stopping,
            let teardown = remoteTeardown,
            teardown.requestAccepted || teardown.startedValidated,
            remoteBarrier?.settled == false,
            remoteDeadlineDuration != stopTimeout
        else { return }
        cancelNegotiationDeadlineTask()
        cancelRemoteDeadlineTask()
        scheduleRemoteDeadline(
            duration: stopTimeout,
            generation: teardown.generation
        )
    }

    private func scheduleRemoteDeadline(
        duration: Duration,
        generation deadlineGeneration: UInt64
    ) {
        guard remoteDeadlineTask == nil else { return }
        let deadlineSleeper = sleeper
        let owner = makeTaskOwner(generation: deadlineGeneration)
        remoteDeadlineOwner = owner
        remoteDeadlineDuration = duration
        remoteDeadlineTask = Task {
            @MainActor [weak self, deadlineSleeper] in
            let didReachDeadline: Bool
            do {
                try await deadlineSleeper.sleep(for: duration)
                didReachDeadline = true
            } catch {
                didReachDeadline = false
            }
            guard let self else { return }
            guard self.clearRemoteDeadlineTask(ifOwnedBy: owner) else {
                return
            }
            guard didReachDeadline, !Task.isCancelled else { return }
            self.reduceRemoteDeadline(generation: deadlineGeneration)
        }
    }

    private func reduceRemoteDeadline(generation deadlineGeneration: UInt64) {
        guard
            remoteTeardown?.generation == deadlineGeneration,
            remoteBarrier?.settled == false
        else { return }
        if remoteTeardown?.observedAbnormalClose != nil {
            settleRemoteBarrier(generation: deadlineGeneration)
            return
        }
        if
            let existing = explicitEndFailure
                ?? remoteTeardown?.nonCloseFailure
                ?? remoteTeardown?.terminalFailure
        {
            remoteTeardown?.retainTerminalFailure(
                VoiceFailure(
                    message: existing.message,
                    retryGate: .reconnectRequired
                )
            )
            explicitEndFailure = nil
        } else {
            remoteTeardown?.retainTerminalFailure(
                sanitizedFailure(
                    message: "Live Voice remote state is unknown; reconnect before retrying.",
                    retryGate: .reconnectRequired
                )
            )
        }
        settleRemoteBarrier(generation: deadlineGeneration)
    }

    private func settleRemoteAfterConnectionReset() {
        guard let teardown = remoteTeardown else {
            remoteBarrier?.settle()
            finishTeardownIfReady(generation: generation)
            return
        }
        remoteTeardown = nil
        remoteStopTask = nil
        cancelNegotiationDeadlineTask()
        cancelRemoteDeadlineTask()
        remoteBarrier?.settle()
        finishTeardownIfReady(generation: teardown.generation)
    }

    private func settleRemoteBarrier(generation settledGeneration: UInt64) {
        guard
            remoteTeardown?.generation == settledGeneration,
            remoteBarrier?.settled == false
        else { return }
        cancelNegotiationDeadlineTask()
        cancelRemoteDeadlineTask()
        remoteBarrier?.settle()
        finishTeardownIfReady(generation: settledGeneration)
    }

    private func finishTeardownIfReady(generation teardownGeneration: UInt64) {
        guard
            localBarrier?.settled == true,
            remoteBarrier?.settled == true,
            terminalTeardownTask == nil
        else { return }

        guard
            let terminalHost = host,
            let terminalHostTeardown = hostTeardown
        else {
            terminalHostDisposalBarrier?.settle()
            finishTerminalPresentation(generation: teardownGeneration)
            return
        }

        let owner = makeTaskOwner(generation: teardownGeneration)
        terminalTeardownOwner = owner
        let closeTask = terminalHostTeardown.closeAndDispose()
        terminalTeardownTask = Task {
            @MainActor [
                weak self,
                weak terminalHost,
                terminalHostTeardown
            ] in
            await closeTask.value
            guard let self else { return }
            guard self.terminalTeardownOwner == owner else { return }
            self.terminalTeardownTask = nil
            self.terminalTeardownOwner = nil
            if
                let terminalHost,
                self.host === terminalHost,
                self.hostTeardown === terminalHostTeardown
            {
                self.host = nil
                self.hostTeardown = nil
            }
            self.terminalHostDisposalBarrier?.settle()
            self.finishTerminalPresentation(
                generation: teardownGeneration
            )
        }
    }

    private func finishTerminalPresentation(generation teardownGeneration: UInt64) {
        guard
            localBarrier?.settled == true,
            remoteBarrier?.settled == true
        else { return }

        let remote = remoteTeardown?.generation == teardownGeneration
            ? remoteTeardown
            : nil
        let remoteFailure = explicitEndFailure
            ?? remote?.observedAbnormalClose
            ?? remote?.terminalFailure
            ?? remote?.nonCloseFailure
        let terminalRetryGate: VoiceRetryGate =
            explicitEndFailure?.retryGate == .reconnectRequired
                || localTeardownFailure?.retryGate == .reconnectRequired
                || remote?.requiredRetryGate == .reconnectRequired
                || remoteFailure?.retryGate == .reconnectRequired
            ? .reconnectRequired
            : .allowed
        remoteTeardown = nil
        remoteStopTask = nil
        cancelNegotiationDeadlineTask()
        cancelRemoteDeadlineTask()

        if let localTeardownFailure {
            publish(
                state: .failed(
                    VoiceFailure(
                        message: localTeardownFailure.message,
                        retryGate: terminalRetryGate
                    )
                )
            )
        } else if let resetAvailability {
            switch resetAvailability {
            case .available:
                publish(state: .idle)
            case let .unavailable(reason):
                publish(state: .unavailable(reason))
            }
        } else if let remoteFailure {
            publish(
                state: .failed(
                    VoiceFailure(
                        message: remoteFailure.message,
                        retryGate: terminalRetryGate
                    )
                )
            )
        } else {
            publish(state: .idle)
        }

        explicitEndFailure = nil
        localTeardownFailure = nil
        resetAvailability = nil
    }

    private func finishFailureWithoutHost(
        message: String,
        retryGate: VoiceRetryGate
    ) {
        resetTransientPresentation()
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

    private func makeTaskOwner(generation: UInt64) -> TaskOwner {
        nextTaskSequence &+= 1
        return TaskOwner(
            generation: generation,
            sequence: nextTaskSequence
        )
    }

    private func clearStartupTask(ifOwnedBy owner: TaskOwner) {
        guard startupTaskOwner == owner else { return }
        startupTask = nil
        startupTaskOwner = nil
    }

    private func cancelStartupTask() {
        startupTask?.cancel()
        startupTask = nil
        startupTaskOwner = nil
    }

    private func clearAnswerApplicationTask(ifOwnedBy owner: TaskOwner) {
        guard answerApplicationOwner == owner else { return }
        answerApplicationTask = nil
        answerApplicationOwner = nil
    }

    private func cancelAnswerApplicationTask() {
        answerApplicationTask?.cancel()
        answerApplicationTask = nil
        answerApplicationOwner = nil
    }

    @discardableResult
    private func clearNegotiationDeadlineTask(
        ifOwnedBy owner: TaskOwner
    ) -> Bool {
        guard negotiationDeadlineOwner == owner else { return false }
        negotiationDeadlineTask = nil
        negotiationDeadlineOwner = nil
        return true
    }

    private func cancelNegotiationDeadlineTask() {
        negotiationDeadlineTask?.cancel()
        negotiationDeadlineTask = nil
        negotiationDeadlineOwner = nil
    }

    @discardableResult
    private func clearRemoteDeadlineTask(
        ifOwnedBy owner: TaskOwner
    ) -> Bool {
        guard remoteDeadlineOwner == owner else { return false }
        remoteDeadlineTask = nil
        remoteDeadlineOwner = nil
        remoteDeadlineDuration = nil
        return true
    }

    private func cancelRemoteDeadlineTask() {
        remoteDeadlineTask?.cancel()
        remoteDeadlineTask = nil
        remoteDeadlineOwner = nil
        remoteDeadlineDuration = nil
    }

    @discardableResult
    private func clearCaptionPublicationTask(
        ifOwnedBy owner: TaskOwner
    ) -> Bool {
        guard captionPublicationOwner == owner else { return false }
        captionPublicationTask = nil
        captionPublicationOwner = nil
        return true
    }

    private func cancelCaptionPublicationTask() {
        captionPublicationTask?.cancel()
        captionPublicationTask = nil
        captionPublicationOwner = nil
    }

    @discardableResult
    private func clearSpeakingTailTask(
        ifOwnedBy owner: TaskOwner
    ) -> Bool {
        guard speakingTailOwner == owner else { return false }
        speakingTailTask = nil
        speakingTailOwner = nil
        return true
    }

    private func cancelSpeakingTailTask() {
        speakingTailTask?.cancel()
        speakingTailTask = nil
        speakingTailOwner = nil
    }

    private func clearMuteTask(ifOwnedBy owner: TaskOwner) {
        guard muteTaskOwner == owner else { return }
        muteTask = nil
        muteTaskOwner = nil
        pendingMutedValue = nil
    }

    private func cancelMuteTask() {
        muteTask?.cancel()
        muteTask = nil
        muteTaskOwner = nil
        pendingMutedValue = nil
    }

    private func resetTransientPresentation() {
        cancelCaptionPublicationTask()
        cancelSpeakingTailTask()
        cancelMuteTask()
        userCaption.clear()
        assistantCaption.clear()
    }

    private func ownsActiveThread(
        eventThreadID: String,
        selectedThreadID: String?
    ) -> Bool {
        guard let startup else { return false }
        return startup.threadID == eventThreadID
            && selectedThreadID == startup.threadID
    }

    private func ownsRetainedThread(_ eventThreadID: String) -> Bool {
        remoteTeardown?.threadID == eventThreadID
    }

    private func retainedRemoteIsMutable(generation: UInt64) -> Bool {
        remoteTeardown?.generation == generation
            && remoteBarrier?.settled != true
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

    private func publishPreservingCaptions(state: LiveVoiceState) {
        presentation = LiveVoicePresentation(
            state: state,
            userCaption: presentation.userCaption,
            assistantCaption: presentation.assistantCaption
        )
    }

    private func publishAccumulatedCaptions(state: LiveVoiceState) {
        presentation = LiveVoicePresentation(
            state: state,
            userCaption: userCaption.caption(role: .user),
            assistantCaption: assistantCaption.caption(role: .assistant)
        )
    }
}
