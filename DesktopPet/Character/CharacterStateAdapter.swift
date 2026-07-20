import Foundation

struct CharacterSnapshotConfiguration: Equatable, Sendable {
    var reducedMotion: Bool
    var renderPolicy: CharacterRenderPolicy
    var avatar: CharacterAvatar
    var scale: CharacterScale
    var panelTarget: CharacterPanelTarget?

    init(
        reducedMotion: Bool,
        renderPolicy: CharacterRenderPolicy,
        avatar: CharacterAvatar,
        scale: CharacterScale,
        panelTarget: CharacterPanelTarget? = nil
    ) {
        self.reducedMotion = reducedMotion
        self.renderPolicy = renderPolicy
        self.avatar = avatar
        self.scale = scale
        self.panelTarget = panelTarget
    }

    static let `default` = CharacterSnapshotConfiguration(
        reducedMotion: false,
        renderPolicy: .active,
        avatar: .female,
        scale: .medium,
        panelTarget: nil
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

    private struct SnapshotContent: Equatable {
        let mode: CharacterMode
        let contextEpoch: UInt64
        let isStreaming: Bool
        let hasActiveTool: Bool
        let reducedMotion: Bool
        let renderPolicy: CharacterRenderPolicy
        let avatar: CharacterAvatar
        let scale: CharacterScale
        let panelTarget: CharacterPanelTarget?
    }

    private struct TrackedTurn {
        let taskID: String?
        let turnID: String
        let petOwned: Bool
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
    private let nowMilliseconds: @MainActor () -> UInt64
    private let onSnapshot: @MainActor (CharacterSnapshot) -> Void
    private let onEvent: @MainActor (CharacterEvent) -> Void

    private(set) var snapshot: CharacterSnapshot?
    private var snapshotContent: SnapshotContent?
    private var snapshotRevision: UInt64 = 0
    private var nextEventSequence: UInt64 = 0
    private var contextEpoch: UInt64 = 0
    private var currentTaskID: String?
    private var trackedTurn: TrackedTurn?
    private var latestTerminalIdentity: TerminalIdentity?
    private var liveRequestIDs: Set<RPCID> = []
    private var lastResponseRevision: UInt64?
    private var isStreaming = false
    private var streamingGeneration: UInt64 = 0
    private var streamingCancellation: (any CharacterDebounceCancellation)?
    private var latestPresentation = PetPresentationState.offline
    private var latestConfiguration = CharacterSnapshotConfiguration.default
    private var hydrated = false

    init(
        scheduler: any CharacterDebounceScheduling = CharacterTaskDebounceScheduler(),
        nowMilliseconds: @escaping @MainActor () -> UInt64 = {
            UInt64(Date().timeIntervalSince1970 * 1_000)
        },
        onSnapshot: @escaping @MainActor (CharacterSnapshot) -> Void,
        onEvent: @escaping @MainActor (CharacterEvent) -> Void
    ) {
        self.scheduler = scheduler
        self.nowMilliseconds = nowMilliseconds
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
        if taskChanged {
            contextEpoch &+= 1
            cancelStreaming(clear: true)
            lastResponseRevision = nil
        }
        if !hydrated || taskChanged {
            currentTaskID = presentation.taskID
            trackedTurn = nil
            latestTerminalIdentity = nil
            liveRequestIDs.removeAll()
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
                if
                    latestTerminalIdentity?.taskID != presentation.taskID
                        || latestTerminalIdentity?.turnID != turnID
                {
                    latestTerminalIdentity = nil
                }
                trackedTurn = TrackedTurn(
                    taskID: presentation.taskID,
                    turnID: turnID,
                    petOwned: presentation.petOwnsTurn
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
        guard latestTerminalIdentity != identity else { return [] }
        latestTerminalIdentity = identity
        guard !suppressEvents else { return [] }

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
        let completion: CharacterTurnCompletion = turn.petOwned ? .standard : .external
        return PendingEvent(kind: .turnCompleted(completion), importance: .normal)
    }

    private func updateRequests(
        _ requests: [PetPresentationRequest],
        suppressEvents: Bool
    ) -> [PendingEvent] {
        let currentIDs = Set(requests.map(\.id))
        let newIDs = currentIDs.subtracting(liveRequestIDs)
        liveRequestIDs = currentIDs
        var events: [PendingEvent] = []
        for request in requests where newIDs.contains(request.id) {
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
            contextEpoch: contextEpoch,
            occurredAtMilliseconds: nowMilliseconds(),
            importance: importance,
            kind: kind
        )
        nextEventSequence &+= 1
        onEvent(event)
    }

    private func publishSnapshot(force: Bool) {
        let content = SnapshotContent(
            mode: CharacterMode(latestPresentation.health),
            contextEpoch: contextEpoch,
            isStreaming: isStreaming,
            hasActiveTool: latestPresentation.activeToolCount > 0,
            reducedMotion: latestConfiguration.reducedMotion,
            renderPolicy: latestConfiguration.renderPolicy,
            avatar: latestConfiguration.avatar,
            scale: latestConfiguration.scale,
            panelTarget: latestConfiguration.panelTarget
        )
        if snapshotContent != nil, snapshotContent != content {
            snapshotRevision &+= 1
        }
        guard force || snapshotContent != content || snapshot == nil else { return }
        snapshotContent = content
        let snapshot = CharacterSnapshot(
            revision: snapshotRevision,
            contextEpoch: content.contextEpoch,
            mode: content.mode,
            isStreaming: content.isStreaming,
            hasActiveTool: content.hasActiveTool,
            reducedMotion: content.reducedMotion,
            renderPolicy: content.renderPolicy,
            avatar: content.avatar,
            scale: content.scale,
            panelTarget: content.panelTarget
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
