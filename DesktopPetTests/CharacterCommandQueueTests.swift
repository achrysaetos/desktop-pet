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
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer, directInteraction: false))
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
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer, directInteraction: false))
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())
    }

    func testRetainedPointerIsRequeuedAfterANewRuntimeSnapshot() throws {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 11)
        let pointer = try XCTUnwrap(CharacterPointer(x: 0.3, y: 0.7))
        queue.replaceSnapshot(current)
        queue.replacePointer(pointer)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer, directInteraction: false))
        queue.commandCompleted(succeeded: true)

        queue.rendererBecameUnavailable()
        queue.rendererBecameReady()

        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer, directInteraction: false))
    }

    func testNewRuntimeReplaysLatestTemperamentWithoutHistoricalEvent() {
        var queue = CharacterCommandQueue()
        let first = snapshot(revision: 20, temperament: temperament(seed: 7))
        let latest = snapshot(revision: 21, temperament: temperament(seed: 11))
        queue.replaceSnapshot(first)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(first, initial: true))
        queue.commandCompleted(succeeded: true)
        queue.enqueue(event(sequence: 22))
        XCTAssertEqual(queue.nextCommand(), .event(event(sequence: 22)))
        queue.commandCompleted(succeeded: true)
        queue.replaceSnapshot(latest)
        XCTAssertEqual(queue.nextCommand(), .snapshot(latest, initial: false))
        queue.commandCompleted(succeeded: true)

        queue.rendererBecameUnavailable()
        queue.rendererBecameReady()

        XCTAssertEqual(queue.nextCommand(), .snapshot(latest, initial: true))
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
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer, directInteraction: false))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .event(event(sequence: 21)))
    }

    func testDirectInteractionIsConsumedOnceAndNeverReplayedToANewRuntime() throws {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 13)
        let pointer = try XCTUnwrap(CharacterPointer(x: 0.05, y: 0.9))
        queue.replaceSnapshot(current)
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)

        queue.replacePointer(pointer, directInteraction: true)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer, directInteraction: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())

        queue.rendererBecameUnavailable()
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer, directInteraction: false))
    }

    func testPreReadyDirectInteractionRetainsPositionWithoutReplayingPress() throws {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 14)
        let pointer = try XCTUnwrap(CharacterPointer(x: 0.8, y: 0.2))
        queue.replaceSnapshot(current)
        queue.replacePointer(pointer, directInteraction: true)

        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(current, initial: true))
        queue.commandCompleted(succeeded: true)
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer, directInteraction: false))
    }

    func testNewerSnapshotDiscardsEventBoundToSupersededSnapshot() {
        var queue = CharacterCommandQueue()
        queue.replaceSnapshot(snapshot(revision: 30))
        queue.rendererBecameReady()
        XCTAssertEqual(queue.nextCommand(), .snapshot(snapshot(revision: 30), initial: true))
        queue.commandCompleted(succeeded: true)

        queue.enqueue(event(sequence: 31))
        queue.replaceSnapshot(snapshot(revision: 32))

        XCTAssertEqual(queue.nextCommand(), .snapshot(snapshot(revision: 32), initial: false))
        queue.commandCompleted(succeeded: true)
        XCTAssertNil(queue.nextCommand())
    }

    func testPendingEventKeepsHigherImportanceAndNewerWinsTies() {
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

        let first = event(sequence: 43, importance: .normal)
        let newer = event(sequence: 44, importance: .normal)
        queue.enqueue(first)
        queue.enqueue(newer)
        XCTAssertEqual(queue.nextCommand(), .event(newer))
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

    private func snapshot(
        revision: UInt64,
        temperament: CharacterTemperament? = nil
    ) -> CharacterSnapshot {
        let temperament = temperament ?? self.temperament(seed: 7)
        return CharacterSnapshot(
            revision: revision,
            mode: .ready,
            isStreaming: false,
            hasActiveTool: false,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: .female,
            scale: .medium,
            panelSide: nil,
            temperament: temperament
        )
    }

    private func event(
        sequence: UInt64,
        importance: CharacterEventImportance = .normal,
        kind: CharacterEventKind = .turnCompleted(.standard)
    ) -> CharacterEvent {
        CharacterEvent(
            sequence: sequence,
            importance: importance,
            kind: kind
        )
    }

    private func temperament(seed: UInt64) -> CharacterTemperament {
        CharacterTemperament(
            vitality: 0.41,
            curiosity: 0.47,
            sociability: 0.53,
            expressiveness: 0.59,
            seed: seed
        )
    }
}
