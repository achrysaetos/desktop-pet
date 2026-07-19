import Foundation

struct CharacterSnapshotConfiguration: Equatable, Sendable {
    var reducedMotion: Bool
    var renderPolicy: CharacterRenderPolicy
    var avatar: CharacterAvatar
    var scale: CharacterScale
    var panelSide: CharacterPanelSide?
    var dancing: Bool
    var temperament: CharacterTemperament

    init(
        reducedMotion: Bool,
        renderPolicy: CharacterRenderPolicy,
        avatar: CharacterAvatar,
        scale: CharacterScale,
        panelSide: CharacterPanelSide?,
        dancing: Bool = false,
        temperament: CharacterTemperament
    ) {
        self.reducedMotion = reducedMotion
        self.renderPolicy = renderPolicy
        self.avatar = avatar
        self.scale = scale
        self.panelSide = panelSide
        self.dancing = dancing
        self.temperament = temperament
    }

    static let `default` = CharacterSnapshotConfiguration(
        reducedMotion: false,
        renderPolicy: .active,
        avatar: .female,
        scale: .medium,
        panelSide: nil,
        dancing: false,
        temperament: CharacterTemperament(
            vitality: 0.41,
            curiosity: 0.47,
            sociability: 0.53,
            expressiveness: 0.59,
            seed: 7
        )
    )
}

struct CharacterCelebrationState: Equatable, Sendable {
    var lastCelebrationTime: Date?
    var nextDance: CharacterDance

    static let `default` = CharacterCelebrationState(
        lastCelebrationTime: nil,
        nextDance: .arms
    )
}

protocol CharacterDebounceCancellation: AnyObject {
    func cancel()
}

@MainActor
protocol CharacterDebounceScheduling: AnyObject {
    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) -> any CharacterDebounceCancellation
}

@MainActor
final class CharacterTaskDebounceScheduler: CharacterDebounceScheduling {
    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) -> any CharacterDebounceCancellation {
        let task = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            action()
        }
        return CharacterTaskDebounceCancellation(task: task)
    }
}

private final class CharacterTaskDebounceCancellation: CharacterDebounceCancellation {
    private let task: Task<Void, Never>

    init(task: Task<Void, Never>) {
        self.task = task
    }

    func cancel() {
        task.cancel()
    }
}

@MainActor
final class CharacterStateAdapter {
    static let streamingDebounceSeconds: TimeInterval = 0.7
    static let celebrationMinimumTurnSeconds: TimeInterval = 20
    static let celebrationCooldownSeconds: TimeInterval = 15 * 60

    private struct SnapshotContent: Equatable {
        let mode: CharacterMode
        let isStreaming: Bool
        let hasActiveTool: Bool
        let reducedMotion: Bool
        let renderPolicy: CharacterRenderPolicy
        let avatar: CharacterAvatar
        let scale: CharacterScale
        let panelSide: CharacterPanelSide?
        let dancing: Bool
        let temperament: CharacterTemperament
    }

    private struct TrackedTurn {
        let taskID: String?
        let turnID: String
        let petOwned: Bool
        let startedAt: Date
    }

    private struct TerminalIdentity: Hashable {
        let taskID: String?
        let turnID: String
        let status: Int
    }

    private struct PendingEvent {
        let kind: CharacterEventKind
        let importance: CharacterEventImportance
    }

    private let scheduler: any CharacterDebounceScheduling
    private let now: @MainActor () -> Date
    private let persistCelebrationState: @MainActor (CharacterCelebrationState) -> Void
    private let onSnapshot: @MainActor (CharacterSnapshot) -> Void
    private let onEvent: @MainActor (CharacterEvent) -> Void

    private(set) var snapshot: CharacterSnapshot?
    private(set) var celebrationState: CharacterCelebrationState
    private var snapshotContent: SnapshotContent?
    private var snapshotRevision: UInt64 = 0
    private var nextEventSequence: UInt64 = 0
    private var currentTaskID: String?
    private var trackedTurn: TrackedTurn?
    private var seenTerminalEvents: Set<TerminalIdentity> = []
    private var seenRequestIDs: Set<RPCID> = []
    private var lastResponseRevision: UInt64?
    private var isStreaming = false
    private var streamingGeneration: UInt64 = 0
    private var streamingCancellation: (any CharacterDebounceCancellation)?
    private var latestPresentation = PetPresentationState.offline
    private var latestConfiguration = CharacterSnapshotConfiguration.default
    private var hydrated = false

    init(
        scheduler: any CharacterDebounceScheduling = CharacterTaskDebounceScheduler(),
        now: @escaping @MainActor () -> Date = Date.init,
        celebrationState: CharacterCelebrationState = .default,
        persistCelebrationState: @escaping @MainActor (CharacterCelebrationState) -> Void = { _ in },
        onSnapshot: @escaping @MainActor (CharacterSnapshot) -> Void,
        onEvent: @escaping @MainActor (CharacterEvent) -> Void
    ) {
        self.scheduler = scheduler
        self.now = now
        self.celebrationState = celebrationState
        self.persistCelebrationState = persistCelebrationState
        self.onSnapshot = onSnapshot
        self.onEvent = onEvent
    }

    func hydrate(
        presentation: PetPresentationState,
        configuration: CharacterSnapshotConfiguration
    ) {
        apply(
            presentation: presentation,
            configuration: configuration,
            suppressEvents: true,
            forceSnapshot: true
        )
        hydrated = true
    }

    func runtimeBecameReady(
        presentation: PetPresentationState,
        configuration: CharacterSnapshotConfiguration
    ) {
        if !hydrated {
            hydrate(presentation: presentation, configuration: configuration)
            return
        }
        apply(
            presentation: presentation,
            configuration: configuration,
            suppressEvents: true,
            forceSnapshot: true
        )
    }

    func update(
        presentation: PetPresentationState,
        configuration: CharacterSnapshotConfiguration
    ) {
        guard hydrated else {
            hydrate(presentation: presentation, configuration: configuration)
            return
        }
        apply(
            presentation: presentation,
            configuration: configuration,
            suppressEvents: false,
            forceSnapshot: false
        )
    }

    func explicitCelebration(_ dance: CharacterDance) {
        emit(.explicitCelebration(dance), importance: .normal)
    }

    func dispose() {
        streamingCancellation?.cancel()
        streamingCancellation = nil
        streamingGeneration &+= 1
    }

    private func apply(
        presentation: PetPresentationState,
        configuration: CharacterSnapshotConfiguration,
        suppressEvents: Bool,
        forceSnapshot: Bool
    ) {
        let taskChanged = hydrated && presentation.taskID != currentTaskID
        if !hydrated || taskChanged {
            currentTaskID = presentation.taskID
            trackedTurn = nil
            seenTerminalEvents.removeAll()
            seenRequestIDs.removeAll()
        }
        let suppressEvents = suppressEvents || taskChanged

        updateStreaming(
            presentation: presentation,
            suppressPulse: suppressEvents || !hydrated
        )
        let pendingEvents = updateTurn(presentation, suppressEvents: suppressEvents)
            + updateRequests(
                presentation.pendingAttentionRequests,
                suppressEvents: suppressEvents
            )
        latestPresentation = presentation
        latestConfiguration = configuration
        publishSnapshot(force: forceSnapshot)
        for pendingEvent in pendingEvents {
            emit(pendingEvent.kind, importance: pendingEvent.importance)
        }
        lastResponseRevision = presentation.responseRevision
        currentTaskID = presentation.taskID
    }

    private func updateStreaming(
        presentation: PetPresentationState,
        suppressPulse: Bool
    ) {
        let ownsActiveTurn = presentation.petOwnsTurn && presentation.turnID != nil
        guard ownsActiveTurn else {
            cancelStreaming(clear: true)
            return
        }
        guard let previousRevision = lastResponseRevision else {
            if suppressPulse { isStreaming = false }
            return
        }
        guard presentation.responseRevision != previousRevision else { return }
        guard !suppressPulse else { return }

        isStreaming = true
        streamingCancellation?.cancel()
        streamingGeneration &+= 1
        let generation = streamingGeneration
        streamingCancellation = scheduler.schedule(after: Self.streamingDebounceSeconds) {
            [weak self] in
            guard let self, self.streamingGeneration == generation else { return }
            self.streamingCancellation = nil
            self.isStreaming = false
            self.publishSnapshot(force: false)
        }
    }

    private func cancelStreaming(clear: Bool) {
        streamingCancellation?.cancel()
        streamingCancellation = nil
        streamingGeneration &+= 1
        if clear { isStreaming = false }
    }

    private func updateTurn(
        _ presentation: PetPresentationState,
        suppressEvents: Bool
    ) -> [PendingEvent] {
        if let turnID = presentation.turnID {
            if
                trackedTurn?.turnID != turnID
                    || trackedTurn?.taskID != presentation.taskID
            {
                trackedTurn = TrackedTurn(
                    taskID: presentation.taskID,
                    turnID: turnID,
                    petOwned: presentation.petOwnsTurn,
                    startedAt: now()
                )
            }
            return []
        }

        guard let trackedTurn, let status = presentation.turnStatus else { return [] }
        let identity = TerminalIdentity(
            taskID: trackedTurn.taskID,
            turnID: trackedTurn.turnID,
            status: terminalStatusCode(status)
        )
        self.trackedTurn = nil
        guard seenTerminalEvents.insert(identity).inserted, !suppressEvents else { return [] }

        switch status {
        case .completed:
            return [completionEvent(for: trackedTurn)]
        case .interrupted:
            return [PendingEvent(kind: .turnInterrupted, importance: .normal)]
        case .failed:
            return [PendingEvent(kind: .turnFailed, importance: .critical)]
        case .unknown:
            return []
        }
    }

    private func completionEvent(for turn: TrackedTurn) -> PendingEvent {
        guard turn.petOwned else {
            return PendingEvent(kind: .turnCompleted(.external), importance: .normal)
        }
        let currentTime = now()
        let lastedLongEnough = currentTime.timeIntervalSince(turn.startedAt)
            >= Self.celebrationMinimumTurnSeconds
        let cooldownPassed = celebrationState.lastCelebrationTime.map {
            currentTime.timeIntervalSince($0) >= Self.celebrationCooldownSeconds
        } ?? true
        guard lastedLongEnough, cooldownPassed else {
            return PendingEvent(kind: .turnCompleted(.standard), importance: .normal)
        }

        let dance = celebrationState.nextDance
        celebrationState.lastCelebrationTime = currentTime
        celebrationState.nextDance = dance.next
        persistCelebrationState(celebrationState)
        return PendingEvent(
            kind: .turnCompleted(dance == .arms ? .celebrationArms : .celebrationSnake),
            importance: .normal
        )
    }

    private func updateRequests(
        _ requests: [PetPresentationRequest],
        suppressEvents: Bool
    ) -> [PendingEvent] {
        var events: [PendingEvent] = []
        for request in requests where seenRequestIDs.insert(request.id).inserted {
            if !suppressEvents {
                events.append(PendingEvent(kind: .requestArrived, importance: .attention))
            }
        }
        return events
    }

    private func emit(
        _ kind: CharacterEventKind,
        importance: CharacterEventImportance
    ) {
        let event = CharacterEvent(
            sequence: nextEventSequence,
            importance: importance,
            kind: kind
        )
        nextEventSequence &+= 1
        onEvent(event)
    }

    private func publishSnapshot(force: Bool) {
        let content = SnapshotContent(
            mode: CharacterMode(latestPresentation.health),
            isStreaming: isStreaming,
            hasActiveTool: latestPresentation.activeToolCount > 0,
            reducedMotion: latestConfiguration.reducedMotion,
            renderPolicy: latestConfiguration.renderPolicy,
            avatar: latestConfiguration.avatar,
            scale: latestConfiguration.scale,
            panelSide: latestConfiguration.panelSide,
            dancing: latestConfiguration.dancing,
            temperament: latestConfiguration.temperament
        )
        if snapshotContent != nil, snapshotContent != content {
            snapshotRevision &+= 1
        }
        guard force || snapshotContent != content || snapshot == nil else { return }
        snapshotContent = content
        let snapshot = CharacterSnapshot(
            revision: snapshotRevision,
            mode: content.mode,
            isStreaming: content.isStreaming,
            hasActiveTool: content.hasActiveTool,
            reducedMotion: content.reducedMotion,
            renderPolicy: content.renderPolicy,
            avatar: content.avatar,
            scale: content.scale,
            panelSide: content.panelSide,
            dancing: content.dancing,
            temperament: content.temperament
        )
        self.snapshot = snapshot
        onSnapshot(snapshot)
    }

    private func terminalStatusCode(_ status: PetPresentationTurnStatus) -> Int {
        switch status {
        case .completed: 0
        case .interrupted: 1
        case .failed: 2
        case .unknown: 3
        }
    }
}

private extension CharacterMode {
    init(_ health: PetPresentationHealth) {
        switch health {
        case .offline: self = .offline
        case .connecting: self = .connecting
        case .needsFolder: self = .needsFolder
        case .ready: self = .ready
        case .working: self = .working
        case .needsApproval: self = .needsApproval
        case .needsInput: self = .needsInput
        case .needsAttention: self = .needsAttention
        case .unknown: self = .unknown
        case .error: self = .error
        }
    }
}
