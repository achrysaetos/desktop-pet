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
        var remoteCleanupTask: Task<Void, Never>?
        var localStopTask:
            Task<Result<Void, VoiceMediaHostError>, Never>?
        var retainedFailure: VoiceFailure?
        var localTeardownFailure: VoiceFailure?

        var answerWasAccepted = false
        var pendingMutedValue: Bool?
        var remoteStopAdmitted = false
        var requestedStopCloseObserved = false
        var connectionResetObserved = false
        var remoteAdmissionFailure: (any Error)?
        var remoteStopFailure: (any Error)?
        var stopDeadlineExpired = false
        var resetAvailability: LiveVoiceAvailability?
        private var remoteSettlementWaiter:
            CheckedContinuation<Void, Never>?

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

        var hasPotentialRemoteWork: Bool {
            remoteSession != nil || admission != nil
        }

        var remoteSettlementObserved: Bool {
            requestedStopCloseObserved
                || connectionResetObserved
                || remoteAdmissionFailure != nil
                || stopDeadlineExpired
        }

        func ensureRemoteCleanup() {
            guard
                remoteCleanupTask == nil,
                hasPotentialRemoteWork
            else { return }

            let currentRemoteSession = remoteSession
            let currentAdmission = admission
            remoteCleanupTask = Task { @MainActor [weak self, currentRemoteSession, currentAdmission] in
                let admitted: (any LiveVoiceRemoteSession)?
                if let currentRemoteSession {
                    admitted = currentRemoteSession
                } else if let currentAdmission {
                    switch await currentAdmission.value {
                    case let .success(remoteSession):
                        self?.remoteSession = remoteSession
                        admitted = remoteSession
                    case let .failure(error):
                        self?.remoteAdmissionFailure = error
                        self?.resumeRemoteSettlementWaiter()
                        return
                    }
                } else {
                    admitted = nil
                }

                guard let admitted else { return }
                do {
                    try await admitted.admitStop()
                    self?.remoteStopAdmitted = true
                } catch {
                    self?.remoteStopFailure = error
                }
            }
        }

        @discardableResult
        func observeRequestedClose() -> Bool {
            guard
                remoteStopAdmitted,
                !stopDeadlineExpired
            else { return false }
            requestedStopCloseObserved = true
            resumeRemoteSettlementWaiter()
            return true
        }

        func observeConnectionReset() {
            connectionResetObserved = true
            resumeRemoteSettlementWaiter()
        }

        func observeStopDeadline() {
            stopDeadlineExpired = true
            resumeRemoteSettlementWaiter()
        }

        func waitForRemoteSettlement() async {
            guard !remoteSettlementObserved else { return }
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    if
                        remoteSettlementObserved
                            || Task.isCancelled
                    {
                        continuation.resume()
                    } else {
                        remoteSettlementWaiter = continuation
                    }
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancelCloseWait()
                }
            }
        }

        private func cancelCloseWait() {
            resumeRemoteSettlementWaiter()
        }

        private func resumeRemoteSettlementWaiter() {
            remoteSettlementWaiter?.resume()
            remoteSettlementWaiter = nil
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
            session.startupTask?.cancel()
            guard session.teardownTask == nil else { return }
            session.deadlineTask?.cancel()
            let localStop = session.host.stopAndDispose()
            _ = await localStop.value
            session.ensureRemoteCleanup()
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
        session.observeConnectionReset()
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
        session.startupTask = Task { @MainActor [weak self, weak session] in
            let offerSDP: String
            do {
                guard let host = session?.host else { return }
                offerSDP = try await host.requestOffer()
            } catch {
                guard
                    let session,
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

            let admission: Task<Result<any LiveVoiceRemoteSession, any Error>, Never>
            do {
                guard
                    let session,
                    self?.ownsActive(session) == true,
                    !Task.isCancelled
                else { return }
                let remote = session.remote
                let threadID = session.threadID
                admission = Task {
                    do {
                        return Result<any LiveVoiceRemoteSession, any Error>
                            .success(
                                try await remote.openRealtime(
                                    threadID: threadID,
                                    offerSDP: offerSDP
                                )
                            )
                    } catch {
                        return .failure(error)
                    }
                }
                session.admission = admission
            }
            let admissionResult = await admission.value

            switch admissionResult {
            case let .success(remoteSession):
                do {
                    guard
                        let session,
                        self?.ownsActive(session) == true,
                        !Task.isCancelled
                    else { return }
                    session.remoteSession = remoteSession
                }
                do {
                    try await remoteSession.waitUntilStarted()
                } catch {
                    guard
                        let session,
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
                guard let session, self?.ownsActive(session) == true else { return }
                session.milestones.insert(.requestAccepted)
                self?.enterListeningIfReady(session)

            case let .failure(error):
                guard
                    let session,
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
        let localStop = session.host.stopAndDispose()
        session.localStopTask = localStop
        let hasPotentialRemoteWork = session.hasPotentialRemoteWork

        if hasPotentialRemoteWork {
            scheduleStopDeadline(for: session)
        }

        session.teardownTask = Task {
            @MainActor [weak self, session, localStop] in
            let localResult = await localStop.value
            if case let .failure(error) = localResult {
                session.localTeardownFailure =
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
                    )
            }
            if hasPotentialRemoteWork {
                session.ensureRemoteCleanup()
                await session.waitForRemoteSettlement()
            }
            self?.finishTeardown(session)
        }
    }

    private func scheduleStopDeadline(for session: Session) {
        let sleeper = sleeper
        let timeout = stopTimeout
        let deadline = Task<Void, Never> {
            @MainActor [session] in
            do {
                try await sleeper.sleep(for: timeout)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            session.observeStopDeadline()
        }
        session.deadlineTask = deadline
    }

    private func finishTeardown(_ session: Session) {
        guard self.session === session else { return }
        session.deadlineTask?.cancel()
        session.deadlineTask = nil

        if
            session.retainedFailure == nil,
            let error = session.remoteAdmissionFailure
        {
            retain(
                sanitizedFailure(
                    message: displayMessage(
                        for: error,
                        fallback: "Codex could not start Live Voice."
                    ),
                    retryGate: .allowed
                ),
                in: session
            )
        }

        if
            session.stopDeadlineExpired,
            !session.requestedStopCloseObserved,
            !session.connectionResetObserved
        {
            if
                session.retainedFailure == nil,
                let error = session.remoteStopFailure
            {
                retain(
                    sanitizedFailure(
                        message: displayMessage(
                            for: error,
                            fallback: "Codex could not stop Live Voice."
                        ),
                        retryGate: .allowed
                    ),
                    in: session
                )
            }
            upgradeForUnknownRemoteState(session)
        }

        if let localFailure = session.localTeardownFailure {
            let retryGate: VoiceRetryGate =
                !session.connectionResetObserved
                    && session.retainedFailure?.retryGate
                        == .reconnectRequired
                ? .reconnectRequired
                : localFailure.retryGate
            publish(
                state: .failed(
                    VoiceFailure(
                        message: localFailure.message,
                        retryGate: retryGate
                    )
                )
            )
        } else if let availability = session.resetAvailability {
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
        case .requested:
            guard !session.observeRequestedClose() else { return }
            let failure = sanitizedFailure(
                message: "Live Voice closed unexpectedly.",
                retryGate: .allowed
            )
            retain(failure, in: session)
            if !wasStopping {
                beginTeardown(
                    session,
                    reason: .failure(failure),
                    resetAvailability: nil
                )
            }

        case .transportClosed where wasStopping:
            break

        case .transportClosed:
            let failure = sanitizedFailure(
                message:
                    "The Live Voice transport closed unexpectedly.",
                retryGate: .allowed
            )
            retain(failure, in: session)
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
            if !wasStopping {
                beginTeardown(
                    session,
                    reason: .failure(failure),
                    resetAvailability: nil
                )
            }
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
