import Combine
import Foundation

enum LiveVoiceStartPolicy {
    static func mayEvaluateContext(in state: LiveVoiceState) -> Bool {
        switch state {
        case .unavailable, .idle, .failed:
            true
        case .requestingPermission, .connecting, .listening, .stopping:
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

    private enum StartupMilestone: Hashable {
        case captureStarted
        case requestAccepted
        case startedValidated
        case answerApplied
        case peerConnected
    }

    @MainActor
    private final class Session {
        let generation: UInt64
        let threadID: String
        let host: any VoiceMediaHosting
        let remote: any LiveVoiceRemoteServing
        var admission:
            Task<Result<any LiveVoiceRemoteSession, any Error>, Never>?
        var remoteSession: (any LiveVoiceRemoteSession)?
        var milestones: Set<StartupMilestone> = []
        var startupTask: Task<Void, Never>?
        var deadlineTask: Task<Void, Never>?
        var teardownTask: Task<Void, Never>?
        var localStopTask:
            Task<Result<Void, VoiceMediaHostError>, Never>?
        var requestedClose = false
        var retainedFailure: VoiceFailure?

        var answerWasAccepted = false
        var pendingMutedValue: Bool?
        var remoteCloseObserved = false
        var stopDeadlineExpired = false
        var resetAvailability: LiveVoiceAvailability?
        private var closeWaiter: CheckedContinuation<Void, Never>?

        init(
            generation: UInt64,
            threadID: String,
            host: any VoiceMediaHosting,
            remote: any LiveVoiceRemoteServing
        ) {
            self.generation = generation
            self.threadID = threadID
            self.host = host
            self.remote = remote
        }

        var isMediaReady: Bool {
            milestones == [
                .captureStarted,
                .requestAccepted,
                .startedValidated,
                .answerApplied,
                .peerConnected,
            ]
        }

        func observeRemoteClose(requested: Bool) {
            remoteCloseObserved = true
            requestedClose = requestedClose || requested
            closeWaiter?.resume()
            closeWaiter = nil
        }

        func observeStopDeadline() {
            stopDeadlineExpired = true
            closeWaiter?.resume()
            closeWaiter = nil
        }

        func waitForRemoteSettlement() async {
            guard !remoteCloseObserved, !stopDeadlineExpired else { return }
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if
                        remoteCloseObserved
                            || stopDeadlineExpired
                            || Task.isCancelled
                    {
                        continuation.resume()
                    } else {
                        closeWaiter = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancelCloseWait()
                }
            }
        }

        private func cancelCloseWait() {
            closeWaiter?.resume()
            closeWaiter = nil
        }
    }

    @Published private(set) var presentation: LiveVoicePresentation

    var state: LiveVoiceState {
        presentation.state
    }

    private let hostFactory: HostFactory
    private let sleeper: any LiveVoiceSleeping
    private let negotiationTimeout: Duration
    private let stopTimeout: Duration

    private weak var mediaMount: (any VoiceMediaViewMounting)?
    private var generation: UInt64 = 0
    private var session: Session?

    init(
        hostFactory: @escaping HostFactory,
        sleeper: any LiveVoiceSleeping = ContinuousLiveVoiceSleeper(),
        negotiationTimeout: Duration = .seconds(20),
        stopTimeout: Duration = .seconds(2)
    ) {
        self.hostFactory = hostFactory
        self.sleeper = sleeper
        self.negotiationTimeout = negotiationTimeout
        self.stopTimeout = stopTimeout
        presentation = LiveVoicePresentation(
            state: .unavailable(.notConnected)
        )
    }

    deinit {
        guard let session else { return }
        Task { @MainActor [session] in
            session.deadlineTask?.cancel()
            session.startupTask?.cancel()
            guard session.teardownTask == nil else { return }
            let localStop = session.host.stopLocalMedia()
            session.host.dispose()
            let close = session.host.closeTransport()
            let remoteSession: (any LiveVoiceRemoteSession)?
            if let admitted = session.remoteSession {
                remoteSession = admitted
            } else if let admission = session.admission {
                let result = await admission.value
                remoteSession = try? result.get()
            } else {
                remoteSession = nil
            }
            try? await remoteSession?.stop()
            _ = await localStop.value
            await close.value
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
                    operationsFactory: {
                        VoiceWebViewOperations(webView: $0)
                    },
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
        guard case let .listening(muted) = state else { return false }
        return setMuted(!muted)
    }

    @discardableResult
    func setMuted(_ muted: Bool) -> Bool {
        guard
            case let .listening(currentMuted) = state,
            currentMuted != muted,
            let session,
            session.teardownTask == nil,
            session.pendingMutedValue == nil
        else { return false }

        session.pendingMutedValue = muted
        Task { @MainActor [weak self, session] in
            do {
                try await session.host.setMuted(muted)
            } catch {
                guard self?.ownsActive(session) == true else { return }
                session.pendingMutedValue = nil
                self?.fail(
                    session,
                    message: self?.displayMessage(
                        for: error,
                        fallback:
                            "The microphone mute state could not be changed."
                    ) ?? "The microphone mute state could not be changed.",
                    retryGate: .allowed
                )
                return
            }
            guard
                self?.ownsActive(session) == true,
                session.pendingMutedValue == muted
            else { return }
            session.pendingMutedValue = nil
            self?.publish(state: .listening(muted: muted))
        }
        return true
    }

    @discardableResult
    func start(
        context: LiveVoiceStartContext,
        remote: any LiveVoiceRemoteServing
    ) -> Bool {
        guard LiveVoiceStartPolicy.mayEvaluateContext(in: state) else {
            return false
        }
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
        guard
            mayStartFromCurrentState,
            session == nil,
            let mediaMount
        else { return false }

        generation &+= 1
        let acceptedGeneration = generation
        publish(state: .requestingPermission)

        let host: any VoiceMediaHosting
        do {
            host = try hostFactory(
                acceptedGeneration,
                mediaMount
            ) { [weak self] event in
                self?.consumeMediaEvent(event)
            }
        } catch {
            publish(
                state: .failed(
                    sanitizedFailure(
                        message: displayMessage(
                            for: error,
                            fallback:
                                "Voice media resources are unavailable."
                        ),
                        retryGate: .allowed
                    )
                )
            )
            return true
        }

        let accepted = Session(
            generation: acceptedGeneration,
            threadID: threadID,
            host: host,
            remote: remote
        )
        session = accepted
        scheduleStartupDeadline(for: accepted)
        beginStartup(for: accepted)
        return true
    }

    func end(reason: LiveVoiceEndReason) {
        guard let session else { return }
        beginTeardown(
            session,
            reason: reason,
            resetAvailability: nil
        )
    }

    func waitForLocalMediaStop() async {
        guard
            let session,
            session.teardownTask != nil,
            let localStop = session.localStopTask
        else { return }
        _ = await localStop.value
    }

    func waitForRemoteTeardown() async {
        let task = session?.teardownTask
        await task?.value
    }

    func waitForTerminalHostDisposal() async {
        let task = session?.teardownTask
        await task?.value
    }

    func connectionDidReset(availability: LiveVoiceAvailability) {
        guard let session else {
            publishAvailability(availability)
            return
        }
        session.resetAvailability = availability
        beginTeardown(
            session,
            reason: .disconnect,
            resetAvailability: availability
        )
        session.observeRemoteClose(requested: true)
        publishAvailability(availability)
    }

    func consume(
        _ event: CodexRealtimeEvent,
        selectedThreadID: String?
    ) {
        guard let session else { return }

        switch event {
        case let .started(threadID, sessionID, version):
            guard ownsActiveThread(
                session,
                eventThreadID: threadID,
                selectedThreadID: selectedThreadID
            ) else { return }
            guard version == .v3 else {
                fail(
                    session,
                    message:
                        "Codex reported an incompatible Live Voice protocol version.",
                    retryGate: .reconnectRequired
                )
                return
            }
            guard sessionID == nil || sessionID == threadID else {
                fail(
                    session,
                    message:
                        "Codex reported an incompatible Live Voice session.",
                    retryGate: .reconnectRequired
                )
                return
            }
            session.milestones.insert(.startedValidated)
            enterListeningIfReady(session)

        case let .sdp(threadID, answerSDP):
            guard
                ownsActiveThread(
                    session,
                    eventThreadID: threadID,
                    selectedThreadID: selectedThreadID
                ),
                !session.answerWasAccepted
            else { return }
            session.answerWasAccepted = true
            Task { @MainActor [weak self, session] in
                do {
                    try await session.host.applyAnswer(answerSDP)
                } catch {
                    guard self?.ownsActive(session) == true else { return }
                    self?.fail(
                        session,
                        message: self?.displayMessage(
                            for: error,
                            fallback:
                                "The Live Voice answer could not be applied."
                        ) ?? "The Live Voice answer could not be applied.",
                        retryGate: .allowed
                    )
                    return
                }
                guard self?.ownsActive(session) == true else { return }
                session.milestones.insert(.answerApplied)
                self?.enterListeningIfReady(session)
            }

        case let .error(threadID, message):
            guard threadID == session.threadID else { return }
            let retryGate: VoiceRetryGate =
                isConfigurationIncompatibility(message.value)
                ? .reconnectRequired
                : .allowed
            fail(
                session,
                message: message.value,
                retryGate: retryGate
            )

        case let .closed(threadID, reason):
            guard threadID == session.threadID else { return }
            consumeClose(reason, for: session)

        case .transcriptDelta, .transcriptDone:
            break
        }
    }

    func consumeProtocolError(threadID: String?, message: String) {
        guard
            let session,
            threadID == nil || threadID == session.threadID
        else { return }
        fail(
            session,
            message: message,
            retryGate: .reconnectRequired
        )
    }

    func consumeMediaEvent(_ event: VoiceMediaEvent) {
        guard let session else { return }

        switch event {
        case let .captureStarted(generation):
            guard ownsActiveGeneration(session, generation) else { return }
            session.milestones.insert(.captureStarted)
            if state == .requestingPermission {
                publish(state: .connecting)
            }
            enterListeningIfReady(session)

        case let .peerState(generation, peerState):
            guard ownsActiveGeneration(session, generation) else { return }
            switch peerState {
            case .connecting:
                if state == .requestingPermission {
                    publish(state: .connecting)
                }
            case .connected:
                session.milestones.insert(.peerConnected)
                enterListeningIfReady(session)
            case .disconnected:
                fail(
                    session,
                    message: "The Live Voice peer disconnected.",
                    retryGate: .allowed
                )
            case .failed:
                fail(
                    session,
                    message:
                        "The Live Voice peer connection failed.",
                    retryGate: .allowed
                )
            case .closed:
                fail(
                    session,
                    message:
                        "The Live Voice peer connection closed.",
                    retryGate: .allowed
                )
            }

        case let .captureStopped(generation):
            guard ownsActiveGeneration(session, generation) else { return }
            fail(
                session,
                message: "Microphone capture stopped unexpectedly.",
                retryGate: .allowed
            )

        case let .failure(generation, message):
            guard ownsActiveGeneration(session, generation) else { return }
            fail(session, message: message, retryGate: .allowed)

        case let .contentProcessTerminated(generation):
            guard ownsActiveGeneration(session, generation) else { return }
            fail(
                session,
                message: "The Live Voice media process stopped.",
                retryGate: .allowed
            )
        }
    }

    private var mayStartFromCurrentState: Bool {
        switch state {
        case .idle:
            true
        case let .failed(failure):
            failure.retryGate == .allowed
        default:
            false
        }
    }

    private func reconcileAvailableIdle() {
        if case .unavailable = state {
            publish(state: .idle)
        }
    }

    private func beginStartup(for session: Session) {
        session.startupTask = Task { @MainActor [weak self, session] in
            let offerSDP: String
            do {
                offerSDP = try await session.host.requestOffer()
            } catch {
                guard
                    self?.ownsActive(session) == true,
                    !Task.isCancelled
                else { return }
                self?.fail(
                    session,
                    message: self?.displayMessage(
                        for: error,
                        fallback:
                            "The microphone could not start Live Voice."
                    ) ?? "The microphone could not start Live Voice.",
                    retryGate: .allowed
                )
                return
            }

            guard
                self?.ownsActive(session) == true,
                !Task.isCancelled
            else { return }

            let admission = Task {
                do {
                    return Result<any LiveVoiceRemoteSession, any Error>
                        .success(
                            try await session.remote.openRealtime(
                                threadID: session.threadID,
                                offerSDP: offerSDP
                            )
                        )
                } catch {
                    return .failure(error)
                }
            }
            session.admission = admission
            let admissionResult = await admission.value

            switch admissionResult {
            case let .success(remoteSession):
                session.remoteSession = remoteSession
                guard
                    self?.ownsActive(session) == true,
                    !Task.isCancelled
                else { return }
                do {
                    try await remoteSession.waitUntilStarted()
                } catch {
                    guard
                        self?.ownsActive(session) == true,
                        !Task.isCancelled
                    else { return }
                    self?.fail(
                        session,
                        message: self?.displayMessage(
                            for: error,
                            fallback:
                                "Codex could not start Live Voice."
                        ) ?? "Codex could not start Live Voice.",
                        retryGate: .allowed
                    )
                    return
                }
                guard self?.ownsActive(session) == true else { return }
                session.milestones.insert(.requestAccepted)
                self?.enterListeningIfReady(session)

            case let .failure(error):
                guard
                    self?.ownsActive(session) == true,
                    !Task.isCancelled
                else { return }
                self?.fail(
                    session,
                    message: self?.displayMessage(
                        for: error,
                        fallback: "Codex could not start Live Voice."
                    ) ?? "Codex could not start Live Voice.",
                    retryGate: .allowed
                )
            }
        }
    }

    private func scheduleStartupDeadline(for session: Session) {
        let sleeper = sleeper
        let timeout = negotiationTimeout
        session.deadlineTask = Task { @MainActor [weak self, session] in
            do {
                try await sleeper.sleep(for: timeout)
            } catch {
                return
            }
            guard
                !Task.isCancelled,
                self?.ownsActive(session) == true,
                !session.isMediaReady
            else { return }
            self?.fail(
                session,
                message: "Live Voice negotiation timed out.",
                retryGate: .allowed
            )
        }
    }

    private func enterListeningIfReady(_ session: Session) {
        guard
            ownsActive(session),
            session.isMediaReady
        else { return }
        session.deadlineTask?.cancel()
        session.deadlineTask = nil
        publish(state: .listening(muted: false))
    }

    private func fail(
        _ session: Session,
        message: String,
        retryGate: VoiceRetryGate
    ) {
        let failure = sanitizedFailure(
            message: message,
            retryGate: retryGate
        )
        retain(failure, in: session)
        beginTeardown(
            session,
            reason: .failure(failure),
            resetAvailability: nil
        )
    }

    private func beginTeardown(
        _ session: Session,
        reason: LiveVoiceEndReason,
        resetAvailability: LiveVoiceAvailability?
    ) {
        if let resetAvailability {
            session.resetAvailability = resetAvailability
        }
        if case let .failure(failure) = reason {
            retain(failure, in: session)
        }
        guard self.session === session else { return }
        guard session.teardownTask == nil else { return }

        publish(state: .stopping)
        session.pendingMutedValue = nil
        session.startupTask?.cancel()
        session.deadlineTask?.cancel()
        session.deadlineTask = nil
        let localStop = session.host.stopLocalMedia()
        session.localStopTask = localStop
        session.host.dispose()
        let close = session.host.closeTransport()

        session.teardownTask = Task {
            @MainActor [weak self, session, localStop] in
            let remoteSession: (any LiveVoiceRemoteSession)?
            if let admitted = session.remoteSession {
                remoteSession = admitted
            } else if let admission = session.admission {
                switch await admission.value {
                case let .success(admitted):
                    session.remoteSession = admitted
                    remoteSession = admitted
                case let .failure(error):
                    remoteSession = nil
                    if session.retainedFailure == nil {
                        self?.retain(
                            self?.sanitizedFailure(
                                message: self?.displayMessage(
                                    for: error,
                                    fallback:
                                        "Codex could not start Live Voice."
                                ) ?? "Codex could not start Live Voice.",
                                retryGate: .allowed
                            ) ?? VoiceFailure(
                                message:
                                    "Codex could not start Live Voice.",
                                retryGate: .allowed
                            ),
                            in: session
                        )
                    }
                }
            } else {
                remoteSession = nil
            }

            var stopFailure: VoiceFailure?
            if let remoteSession {
                do {
                    try await remoteSession.stop()
                } catch {
                    stopFailure = self?.sanitizedFailure(
                        message: self?.displayMessage(
                            for: error,
                            fallback: "Codex could not stop Live Voice."
                        ) ?? "Codex could not stop Live Voice.",
                        retryGate: .allowed
                    )
                }

                if !session.remoteCloseObserved {
                    let observedClose = await self?.waitForRemoteCloseOrDeadline(
                        session
                    ) ?? false
                    if !observedClose {
                        self?.upgradeForUnknownRemoteState(session)
                    }
                }
            }

            if
                !session.requestedClose,
                !session.remoteCloseObserved,
                let stopFailure
            {
                self?.retain(stopFailure, in: session)
            }

            let localResult = await localStop.value
            if case let .failure(error) = localResult {
                self?.retain(
                    self?.sanitizedFailure(
                        message: self?.displayMessage(
                            for: error,
                            fallback:
                                "Microphone capture did not release."
                        ) ?? "Microphone capture did not release.",
                        retryGate: .allowed
                    ) ?? VoiceFailure(
                        message: "Microphone capture did not release.",
                        retryGate: .allowed
                    ),
                    in: session
                )
            }

            await close.value
            self?.finishTeardown(session)
        }
    }

    private func waitForRemoteCloseOrDeadline(
        _ session: Session
    ) async -> Bool {
        let sleeper = sleeper
        let timeout = stopTimeout
        let deadline = Task<Void, Never> {
            do {
                try await sleeper.sleep(for: timeout)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            session.observeStopDeadline()
        }
        session.deadlineTask = deadline
        await session.waitForRemoteSettlement()
        let observed = session.remoteCloseObserved
        deadline.cancel()
        session.deadlineTask = nil
        return observed
    }

    private func finishTeardown(_ session: Session) {
        guard self.session === session else { return }
        session.deadlineTask?.cancel()
        session.deadlineTask = nil

        if let availability = session.resetAvailability {
            publishAvailability(availability)
        } else if let failure = session.retainedFailure {
            publish(state: .failed(failure))
        } else {
            publish(state: .idle)
        }

        self.session = nil
        session.teardownTask = nil
    }

    private func consumeClose(
        _ reason: RealtimeCloseReason,
        for session: Session
    ) {
        let wasStopping = session.teardownTask != nil
        switch reason {
        case .requested where wasStopping:
            session.observeRemoteClose(requested: true)

        case .requested:
            retain(
                sanitizedFailure(
                    message: "Live Voice closed unexpectedly.",
                    retryGate: .allowed
                ),
                in: session
            )
            session.observeRemoteClose(requested: false)
            beginTeardown(
                session,
                reason: .failure(
                    sanitizedFailure(
                        message: "Live Voice closed unexpectedly.",
                        retryGate: .allowed
                    )
                ),
                resetAvailability: nil
            )

        case .transportClosed where wasStopping:
            break

        case .transportClosed:
            let failure = sanitizedFailure(
                message:
                    "The Live Voice transport closed unexpectedly.",
                retryGate: .allowed
            )
            retain(failure, in: session)
            session.observeRemoteClose(requested: false)
            beginTeardown(
                session,
                reason: .failure(failure),
                resetAvailability: nil
            )

        case .error, .other:
            let failure = sanitizedFailure(
                message: closeFailureMessage(reason),
                retryGate: .allowed
            )
            retain(failure, in: session)
            session.observeRemoteClose(requested: false)
            beginTeardown(
                session,
                reason: .failure(failure),
                resetAvailability: nil
            )
        }
    }

    private func upgradeForUnknownRemoteState(_ session: Session) {
        let message = session.retainedFailure?.message
            ?? "Live Voice remote state is unknown; reconnect before retrying."
        session.retainedFailure = VoiceFailure(
            message: message,
            retryGate: .reconnectRequired
        )
    }

    private func retain(
        _ failure: VoiceFailure,
        in session: Session
    ) {
        guard let existing = session.retainedFailure else {
            session.retainedFailure = failure
            return
        }
        if existing.retryGate == .reconnectRequired {
            return
        }
        if failure.retryGate == .reconnectRequired {
            session.retainedFailure = failure
        }
    }

    private func ownsActive(_ candidate: Session) -> Bool {
        session === candidate
            && candidate.teardownTask == nil
    }

    private func ownsActiveGeneration(
        _ candidate: Session,
        _ eventGeneration: UInt64
    ) -> Bool {
        ownsActive(candidate)
            && candidate.generation == eventGeneration
            && candidate.host.generation == eventGeneration
    }

    private func ownsActiveThread(
        _ candidate: Session,
        eventThreadID: String,
        selectedThreadID: String?
    ) -> Bool {
        ownsActive(candidate)
            && candidate.threadID == eventThreadID
            && selectedThreadID == candidate.threadID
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
        if
            let localized = error as? any LocalizedError,
            let description = localized.errorDescription,
            !description.isEmpty
        {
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

    private func closeFailureMessage(
        _ reason: RealtimeCloseReason
    ) -> String {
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

    private func publishAvailability(
        _ availability: LiveVoiceAvailability
    ) {
        switch availability {
        case .available:
            publish(state: .idle)
        case let .unavailable(reason):
            publish(state: .unavailable(reason))
        }
    }

    private func publish(state: LiveVoiceState) {
        presentation = LiveVoicePresentation(state: state)
    }
}
