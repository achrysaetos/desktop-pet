import Foundation

enum CharacterBridgeCommand: Equatable, Sendable {
    case snapshot(CharacterSnapshot, initial: Bool)
    case pointer(CharacterPointer?, directInteraction: Bool)
    case event(CharacterEvent)
}

struct CharacterCommandQueue: Sendable {
    private struct PendingEvent: Sendable {
        let event: CharacterEvent
        let snapshotRevision: UInt64
    }

    private var latestSnapshot: CharacterSnapshot?
    private var latestPointer: CharacterPointer?
    private var hasLatestPointer = false
    private var snapshotPending = false
    private var pointerPending = false
    private var directInteractionPending = false
    private var pendingEvent: PendingEvent?
    private var inFlight: CharacterBridgeCommand?
    private var rendererIsReady = false
    private var needsInitialSnapshot = true
    private var eventDispatchedSincePointer = false

    private(set) var isUsable = false
    private(set) var isDisposed = false

    mutating func replaceSnapshot(_ snapshot: CharacterSnapshot) {
        guard !isDisposed else { return }
        latestSnapshot = snapshot
        if let pendingEvent, snapshot.revision > pendingEvent.snapshotRevision {
            self.pendingEvent = nil
        }
        if rendererIsReady {
            snapshotPending = true
        }
    }

    mutating func replacePointer(
        _ pointer: CharacterPointer?,
        directInteraction: Bool = false
    ) {
        guard !isDisposed else { return }
        latestPointer = pointer
        hasLatestPointer = true
        pointerPending = true
        if rendererIsReady, pointer != nil, directInteraction {
            directInteractionPending = true
        }
    }

    mutating func enqueue(_ event: CharacterEvent) {
        guard !isDisposed, rendererIsReady, let latestSnapshot else { return }
        if let pendingEvent,
           event.importance.priority < pendingEvent.event.importance.priority {
            return
        }
        pendingEvent = PendingEvent(
            event: event,
            snapshotRevision: latestSnapshot.revision
        )
    }

    mutating func rendererBecameReady() {
        guard !isDisposed else { return }
        rendererIsReady = true
        isUsable = false
        needsInitialSnapshot = true
        inFlight = nil
        pendingEvent = nil
        snapshotPending = latestSnapshot != nil
        pointerPending = hasLatestPointer
        directInteractionPending = false
        eventDispatchedSincePointer = false
    }

    mutating func rendererBecameUnavailable() {
        guard !isDisposed else { return }
        rendererIsReady = false
        isUsable = false
        needsInitialSnapshot = true
        snapshotPending = false
        directInteractionPending = false
        pendingEvent = nil
        inFlight = nil
        eventDispatchedSincePointer = false
    }

    mutating func nextCommand() -> CharacterBridgeCommand? {
        guard !isDisposed, rendererIsReady, inFlight == nil else { return nil }

        let command: CharacterBridgeCommand
        if snapshotPending, let latestSnapshot {
            snapshotPending = false
            command = .snapshot(latestSnapshot, initial: needsInitialSnapshot)
        } else if
            isUsable,
            let pendingEvent,
            !eventDispatchedSincePointer
        {
            self.pendingEvent = nil
            eventDispatchedSincePointer = true
            command = .event(pendingEvent.event)
        } else if isUsable, pointerPending {
            pointerPending = false
            eventDispatchedSincePointer = false
            command = .pointer(
                latestPointer,
                directInteraction: directInteractionPending
            )
            directInteractionPending = false
        } else if isUsable, let pendingEvent {
            self.pendingEvent = nil
            eventDispatchedSincePointer = true
            command = .event(pendingEvent.event)
        } else {
            return nil
        }
        inFlight = command
        return command
    }

    mutating func commandCompleted(succeeded: Bool) {
        guard let command = inFlight else { return }
        inFlight = nil
        if case let .snapshot(_, initial) = command, initial, succeeded {
            needsInitialSnapshot = false
            isUsable = true
        }
    }

    mutating func requestSnapshotResync() {
        guard !isDisposed, rendererIsReady, latestSnapshot != nil else { return }
        snapshotPending = true
    }

    mutating func dispose() {
        guard !isDisposed else { return }
        isDisposed = true
        isUsable = false
        rendererIsReady = false
        snapshotPending = false
        pointerPending = false
        directInteractionPending = false
        pendingEvent = nil
        inFlight = nil
        latestSnapshot = nil
        latestPointer = nil
        hasLatestPointer = false
        eventDispatchedSincePointer = false
    }
}

private extension CharacterEventImportance {
    var priority: Int {
        switch self {
        case .ambient: 0
        case .normal: 1
        case .attention: 2
        case .critical: 3
        }
    }
}
