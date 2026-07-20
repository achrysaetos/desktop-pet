import XCTest
@testable import DesktopPet

final class CharacterCommandQueueTests: XCTestCase {
    func testPreReadyUpdatesCompactAndEventsAreDiscarded() throws {
        var queue = CharacterCommandQueue()
        let first = snapshot(revision: 1)
        let latest = snapshot(revision: 2)
        let pointer = try XCTUnwrap(CharacterPointer(x: 0.25, y: 0.75))

        queue.replaceSnapshot(first)
        queue.replaceSnapshot(latest)
        queue.replacePointer(pointer)
        queue.enqueue(event(sequence: 1))
        XCTAssertNil(queue.nextCommand())

        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(latest, initial: true))
        XCTAssertFalse(queue.isUsable)
        queue.commandCompleted(succeeded: true)
        XCTAssertTrue(queue.isUsable)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer))
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())
    }

    func testReadyQueueRetainsOnlyLatestValuesAndOnePendingEvent() throws {
        var queue = CharacterCommandQueue()
        let first = snapshot(revision: 1)
        let latest = snapshot(revision: 3)
        let pointer = try XCTUnwrap(CharacterPointer(x: 0.6, y: 0.4))

        queue.replaceSnapshot(first)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(first, initial: true))
        queue.replaceSnapshot(latest)
        queue.replacePointer(pointer)
        queue.enqueue(event(sequence: 4))
        queue.enqueue(event(sequence: 5))
        queue.commandCompleted(succeeded: true)

        XCTAssertEqual(queue.nextCommand(), .snapshot(latest, initial: false))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .event(event(sequence: 5)))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer))
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())
    }

    func testPointerStateIsClearedAcrossRendererRecovery() throws {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 11)
        let pointer = try XCTUnwrap(
            CharacterPointer(x: 0.3, y: 0.7, directInteraction: true)
        )
        queue.replaceSnapshot(current)
        queue.replacePointer(pointer)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer))
        queue.commandCompleted(succeeded: true)

        queue.rendererBecameUnavailable()
        queue.rendererBecameReady()

        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())
    }

    func testEventsLeadPointersButCannotStarveThem() throws {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 12)
        let pointer = try XCTUnwrap(CharacterPointer(x: 0.4, y: 0.6))
        queue.replaceSnapshot(current)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        queue.replacePointer(pointer)
        queue.enqueue(event(sequence: 20))

        XCTAssertEqual(queue.nextCommand(), .event(event(sequence: 20)))
        queue.enqueue(event(sequence: 21))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .event(event(sequence: 21)))
    }

    func testSameEpochSnapshotPreservesPendingEvent() {
        var queue = CharacterCommandQueue()
        queue.replaceSnapshot(snapshot(revision: 30))
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(snapshot(revision: 30), initial: true))
        queue.commandCompleted(succeeded: true)

        queue.enqueue(event(sequence: 31))
        queue.replaceSnapshot(snapshot(revision: 32))

        XCTAssertEqual(queue.nextCommand(), .snapshot(snapshot(revision: 32), initial: false))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .event(event(sequence: 31)))
    }

    func testSameEpochRecoveryPreservesQueuedAndUnavailableEvents() {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 33, contextEpoch: 2)
        let queued = event(sequence: 34, contextEpoch: 2, kind: .turnCompleted(.standard))
        let unavailable = event(sequence: 35, contextEpoch: 2, kind: .requestArrived)
        queue.replaceSnapshot(current)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)

        queue.enqueue(queued)
        queue.rendererBecameUnavailable()
        queue.enqueue(unavailable)
        queue.rendererBecameReady()

        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .event(queued))
    }

    func testPreviouslyUsableQueueAcceptsSameEpochEventWhileRendererIsUnavailable() {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 35, contextEpoch: 2)
        let unavailable = event(sequence: 36, contextEpoch: 2, kind: .requestArrived)
        queue.replaceSnapshot(current)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)

        queue.rendererBecameUnavailable()
        queue.enqueue(unavailable)
        queue.rendererBecameReady()

        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .event(unavailable))
    }

    func testSameEpochRecoveryRestoresUnacknowledgedInFlightEvent() {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 36, contextEpoch: 2)
        let inFlight = event(sequence: 37, contextEpoch: 2, kind: .turnFailed)
        queue.replaceSnapshot(current)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)

        queue.enqueue(inFlight)
        XCTAssertEqual(queue.nextCommand(), .event(inFlight))
        queue.rendererBecameUnavailable()
        queue.rendererBecameReady()

        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .event(inFlight))
    }

    func testFailedInFlightEventIsRetriedAfterSameEpochRecovery() {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 37, contextEpoch: 2)
        let rejected = event(sequence: 38, contextEpoch: 2, kind: .turnFailed)
        queue.replaceSnapshot(current)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)

        queue.enqueue(rejected)
        XCTAssertEqual(queue.nextCommand(), .event(rejected))
        queue.commandCompleted(succeeded: false)
        queue.rendererBecameUnavailable()
        queue.rendererBecameReady()

        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .event(rejected))
    }

    func testEpochChangeDropsInFlightEventRestoredByRendererUnavailability() {
        var queue = CharacterCommandQueue()
        let previous = snapshot(revision: 60, contextEpoch: 4)
        let replacement = snapshot(revision: 61, contextEpoch: 5)
        let stale = event(sequence: 62, contextEpoch: 4, kind: .turnFailed)
        queue.replaceSnapshot(previous)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(previous, initial: true))
        queue.commandCompleted(succeeded: true)

        queue.enqueue(stale)
        XCTAssertEqual(queue.nextCommand(), .event(stale))
        queue.replaceSnapshot(replacement)
        queue.rendererBecameUnavailable()
        queue.rendererBecameReady()

        XCTAssertEqual(queue.nextCommand(), .snapshot(replacement, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())
    }

    func testEpochChangeDropsInFlightEventRestoredByFailedCompletion() {
        var queue = CharacterCommandQueue()
        let previous = snapshot(revision: 63, contextEpoch: 4)
        let replacement = snapshot(revision: 64, contextEpoch: 5)
        let stale = event(sequence: 65, contextEpoch: 4, kind: .turnFailed)
        queue.replaceSnapshot(previous)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(previous, initial: true))
        queue.commandCompleted(succeeded: true)

        queue.enqueue(stale)
        XCTAssertEqual(queue.nextCommand(), .event(stale))
        queue.replaceSnapshot(replacement)
        queue.commandCompleted(succeeded: false)

        XCTAssertEqual(queue.nextCommand(), .snapshot(replacement, initial: false))
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())
    }

    func testEpochChangeDuringRecoveryClearsPreservedEvent() {
        var queue = CharacterCommandQueue()
        let previous = snapshot(revision: 38, contextEpoch: 2)
        let replacement = snapshot(revision: 39, contextEpoch: 3)
        queue.replaceSnapshot(previous)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(previous, initial: true))
        queue.commandCompleted(succeeded: true)

        queue.enqueue(event(sequence: 40, contextEpoch: 2, kind: .turnFailed))
        queue.rendererBecameUnavailable()
        queue.replaceSnapshot(replacement)
        queue.rendererBecameReady()

        XCTAssertEqual(queue.nextCommand(), .snapshot(replacement, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())
    }

    func testEpochChangingSnapshotClearsPendingEventAndPointer() throws {
        var queue = CharacterCommandQueue()
        queue.replaceSnapshot(snapshot(revision: 30, contextEpoch: 1))
        queue.rendererBecameReady()
        XCTAssertEqual(
            queue.nextCommand(),
            .snapshot(snapshot(revision: 30, contextEpoch: 1), initial: true)
        )
        queue.commandCompleted(succeeded: true)

        queue.enqueue(event(sequence: 31, contextEpoch: 1))
        queue.replacePointer(try XCTUnwrap(CharacterPointer(x: 0.2, y: 0.8)))
        queue.replaceSnapshot(snapshot(revision: 32, contextEpoch: 2))

        XCTAssertEqual(
            queue.nextCommand(),
            .snapshot(snapshot(revision: 32, contextEpoch: 2), initial: false)
        )
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())
    }

    func testSemanticEventCoalescingUsesLifecyclePrecedence() {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 40)
        queue.replaceSnapshot(current)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)

        let failure = event(sequence: 41, importance: .critical, kind: .turnFailed)
        queue.enqueue(failure)
        queue.enqueue(event(sequence: 42, importance: .attention, kind: .requestArrived))
        XCTAssertEqual(queue.nextCommand(), .event(failure))
        queue.commandCompleted(succeeded: true)

        let first = event(sequence: 43, importance: .normal, kind: .requestArrived)
        let newer = event(sequence: 44, importance: .normal, kind: .requestArrived)
        queue.enqueue(first)
        queue.enqueue(newer)
        XCTAssertEqual(queue.nextCommand(), .event(newer))
        queue.commandCompleted(succeeded: true)

        let completion = event(sequence: 45, kind: .turnCompleted(.standard))
        let laterRequest = event(sequence: 46, importance: .attention, kind: .requestArrived)
        queue.enqueue(completion)
        queue.enqueue(laterRequest)
        XCTAssertEqual(queue.nextCommand(), .event(completion))
        queue.commandCompleted(succeeded: true)

        queue.enqueue(event(sequence: 47, importance: .attention, kind: .requestArrived))
        let interruption = event(sequence: 48, kind: .turnInterrupted)
        queue.enqueue(interruption)
        XCTAssertEqual(queue.nextCommand(), .event(interruption))
        queue.commandCompleted(succeeded: true)

        queue.enqueue(event(sequence: 49, kind: .exceptionalSuccess))
        let laterFailure = event(sequence: 50, importance: .critical, kind: .turnFailed)
        queue.enqueue(laterFailure)
        XCTAssertEqual(queue.nextCommand(), .event(laterFailure))
        queue.commandCompleted(succeeded: true)

        queue.enqueue(event(sequence: 51, importance: .critical, kind: .turnFailed))
        let laterInterruption = event(sequence: 52, kind: .turnInterrupted)
        queue.enqueue(laterInterruption)
        XCTAssertEqual(queue.nextCommand(), .event(laterInterruption))
    }

    func testWrongEpochEventIsDiscarded() {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 51, contextEpoch: 3)
        queue.replaceSnapshot(current)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)

        queue.enqueue(event(sequence: 52, contextEpoch: 2, kind: .turnFailed))
        XCTAssertNil(queue.nextCommand())
    }

    func testDirectPressLatchUsesLatestCoordinatesThenDeliversPendingNull() throws {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 50)
        queue.replaceSnapshot(current)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)

        queue.replacePointer(
            try XCTUnwrap(CharacterPointer(x: 0.1, y: 0.2, directInteraction: true))
        )
        queue.replacePointer(try XCTUnwrap(CharacterPointer(x: 0.7, y: 0.8)))
        queue.replacePointer(nil)

        XCTAssertEqual(
            queue.nextCommand(),
            .pointer(try XCTUnwrap(CharacterPointer(x: 0.7, y: 0.8, directInteraction: true)))
        )
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .pointer(nil))
    }

    func testSnapshotResyncAndContextRestoreAreExplicitAndDisposeIsIdempotent() {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 8)
        queue.replaceSnapshot(current)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)

        queue.requestSnapshotResync()
        queue.requestSnapshotResync()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: false))
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())

        queue.dispose()
        queue.dispose()
        queue.replaceSnapshot(snapshot(revision: 9))
        queue.enqueue(event(sequence: 10))
        XCTAssertTrue(queue.isDisposed)
        XCTAssertNil(queue.nextCommand())
    }

    private func snapshot(revision: UInt64, contextEpoch: UInt64 = 0) -> CharacterSnapshot {
        CharacterSnapshot(
            revision: revision,
            contextEpoch: contextEpoch,
            mode: .ready,
            isStreaming: false,
            hasActiveTool: false,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: .female,
            scale: .medium
        )
    }

    private func event(
        sequence: UInt64,
        contextEpoch: UInt64 = 0,
        importance: CharacterEventImportance = .normal,
        kind: CharacterEventKind = .turnCompleted(.standard)
    ) -> CharacterEvent {
        CharacterEvent(
            sequence: sequence,
            contextEpoch: contextEpoch,
            importance: importance,
            kind: kind
        )
    }
}
