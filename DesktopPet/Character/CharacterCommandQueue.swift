import Foundation

enum CharacterBridgeCommand: Equatable, Sendable {
    case snapshot(CharacterSnapshot, initial: Bool)
    case pointer(CharacterPointer?)
    case event(CharacterEvent)
}

struct CharacterCommandQueue: Sendable {
    private var latestSnapshot: CharacterSnapshot?
    private var latestPointer: CharacterPointer?
    private var snapshotPending = false
    private var pointerPending = false
    private var pendingEvent: CharacterEvent?
    private var inFlight: CharacterBridgeCommand?
    private var rendererIsReady = false
    private var needsInitialSnapshot = true

    private(set) var isUsable = false
    private(set) var isDisposed = false

    mutating func replaceSnapshot(_ snapshot: CharacterSnapshot) {
        guard !isDisposed else { return }
        latestSnapshot = snapshot
        if rendererIsReady {
            snapshotPending = true
        }
    }

    mutating func replacePointer(_ pointer: CharacterPointer?) {
        guard !isDisposed else { return }
        latestPointer = pointer
        pointerPending = true
    }

    mutating func enqueue(_ event: CharacterEvent) {
        guard !isDisposed, rendererIsReady else { return }
        pendingEvent = event
    }

    mutating func rendererBecameReady() {
        guard !isDisposed else { return }
        rendererIsReady = true
        isUsable = false
        needsInitialSnapshot = true
        inFlight = nil
        pendingEvent = nil
        snapshotPending = latestSnapshot != nil
    }

    mutating func rendererBecameUnavailable() {
        guard !isDisposed else { return }
        rendererIsReady = false
        isUsable = false
        needsInitialSnapshot = true
        snapshotPending = false
        pendingEvent = nil
        inFlight = nil
    }

    mutating func nextCommand() -> CharacterBridgeCommand? {
        guard !isDisposed, rendererIsReady, inFlight == nil else { return nil }

        let command: CharacterBridgeCommand
        if snapshotPending, let latestSnapshot {
            snapshotPending = false
            command = .snapshot(latestSnapshot, initial: needsInitialSnapshot)
        } else if isUsable, pointerPending {
            pointerPending = false
            command = .pointer(latestPointer)
        } else if isUsable, let event = pendingEvent {
            pendingEvent = nil
            command = .event(event)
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
        pendingEvent = nil
        inFlight = nil
        latestSnapshot = nil
        latestPointer = nil
    }
}
