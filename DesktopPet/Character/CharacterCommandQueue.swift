import Foundation

enum CharacterBridgeCommand: Equatable, Sendable {
    case snapshot(CharacterSnapshot, initial: Bool)
    case pointer(CharacterPointer?)
    case event(CharacterEvent)
}

struct CharacterCommandQueue: Sendable {
    private struct PendingEvent: Sendable {
        let event: CharacterEvent
    }

    private var latestSnapshot: CharacterSnapshot?
    private var latestPointer: CharacterPointer?
    private var hasLatestPointer = false
    private var snapshotPending = false
    private var pointerPending = false
    private var latchedDirectPointer: CharacterPointer?
    private var pendingNullAfterDirectPointer = false
    private var pendingEvent: PendingEvent?
    private var inFlight: CharacterBridgeCommand?
    private var rendererIsReady = false
    private var needsInitialSnapshot = true
    private var eventDispatchedSincePointer = false
    private var hasBeenUsable = false

    private(set) var isUsable = false
    private(set) var isDisposed = false

    mutating func replaceSnapshot(_ snapshot: CharacterSnapshot) {
        guard !isDisposed else { return }
        if let latestSnapshot, latestSnapshot.contextEpoch != snapshot.contextEpoch {
            pendingEvent = nil
            clearPointerState()
        }
        latestSnapshot = snapshot
        if rendererIsReady {
            snapshotPending = true
        }
    }

    mutating func replacePointer(_ pointer: CharacterPointer?) {
        guard !isDisposed else { return }
        guard let pointer else {
            if latchedDirectPointer != nil {
                pendingNullAfterDirectPointer = true
            } else {
                latestPointer = nil
                hasLatestPointer = true
            }
            pointerPending = true
            return
        }

        latestPointer = CharacterPointer(x: pointer.x, y: pointer.y)
        hasLatestPointer = true
        if pointer.directInteraction {
            latchedDirectPointer = pointer
            pendingNullAfterDirectPointer = false
        } else if latchedDirectPointer != nil {
            latchedDirectPointer = CharacterPointer(
                x: pointer.x,
                y: pointer.y,
                directInteraction: true
            )
        }
        pointerPending = true
    }

    mutating func enqueue(_ event: CharacterEvent) {
        guard
            !isDisposed,
            rendererIsReady || hasBeenUsable,
            let latestSnapshot,
            event.contextEpoch == latestSnapshot.contextEpoch
        else { return }
        if let pendingEvent {
            self.pendingEvent = PendingEvent(
                event: coalesced(pending: pendingEvent.event, incoming: event)
            )
        } else {
            pendingEvent = PendingEvent(event: event)
        }
    }

    mutating func rendererBecameReady() {
        guard !isDisposed else { return }
        rendererIsReady = true
        isUsable = false
        needsInitialSnapshot = true
        inFlight = nil
        snapshotPending = latestSnapshot != nil
        pointerPending = hasLatestPointer
        eventDispatchedSincePointer = false
    }

    mutating func rendererBecameUnavailable() {
        guard !isDisposed else { return }
        restoreInFlightEvent()
        rendererIsReady = false
        isUsable = false
        needsInitialSnapshot = true
        snapshotPending = false
        inFlight = nil
        eventDispatchedSincePointer = false
        clearPointerState()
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
            let pointer: CharacterPointer?
            if let latchedDirectPointer {
                pointer = latchedDirectPointer
                self.latchedDirectPointer = nil
                if pendingNullAfterDirectPointer {
                    latestPointer = nil
                    hasLatestPointer = true
                    pendingNullAfterDirectPointer = false
                    pointerPending = true
                } else {
                    pointerPending = false
                }
            } else {
                pointer = latestPointer
                pointerPending = false
            }
            eventDispatchedSincePointer = false
            command = .pointer(pointer)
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
        if !succeeded, case let .event(event) = command {
            mergePendingEvent(event)
        }
        inFlight = nil
        if case let .snapshot(_, initial) = command, initial, succeeded {
            needsInitialSnapshot = false
            isUsable = true
            hasBeenUsable = true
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
        pendingEvent = nil
        inFlight = nil
        latestSnapshot = nil
        latestPointer = nil
        hasLatestPointer = false
        latchedDirectPointer = nil
        pendingNullAfterDirectPointer = false
        eventDispatchedSincePointer = false
        hasBeenUsable = false
    }

    private mutating func clearPointerState() {
        latestPointer = nil
        hasLatestPointer = false
        pointerPending = false
        latchedDirectPointer = nil
        pendingNullAfterDirectPointer = false
    }

    private mutating func restoreInFlightEvent() {
        guard case let .event(event) = inFlight else { return }
        mergePendingEvent(event)
    }

    private mutating func mergePendingEvent(_ event: CharacterEvent) {
        guard
            let latestSnapshot,
            event.contextEpoch == latestSnapshot.contextEpoch
        else { return }
        if let pendingEvent {
            self.pendingEvent = PendingEvent(
                event: coalesced(pending: event, incoming: pendingEvent.event)
            )
        } else {
            pendingEvent = PendingEvent(event: event)
        }
    }

    private func coalesced(
        pending: CharacterEvent,
        incoming: CharacterEvent
    ) -> CharacterEvent {
        let pendingClass = pending.kind.semanticClass
        let incomingClass = incoming.kind.semanticClass
        if pendingClass == incomingClass {
            return incoming
        }
        if
            (pendingClass == .success && incomingClass == .failure)
                || (pendingClass == .failure && incomingClass == .success)
        {
            return incomingClass == .failure ? incoming : pending
        }
        if pendingClass == .request || incomingClass == .request {
            return incomingClass == .request ? pending : incoming
        }
        return incoming
    }
}

private extension CharacterEventKind {
    enum SemanticClass: Equatable {
        case request
        case success
        case interruption
        case failure
    }

    var semanticClass: SemanticClass {
        switch self {
        case .requestArrived:
            .request
        case .turnCompleted, .exceptionalSuccess:
            .success
        case .turnInterrupted:
            .interruption
        case .turnFailed:
            .failure
        }
    }
}
