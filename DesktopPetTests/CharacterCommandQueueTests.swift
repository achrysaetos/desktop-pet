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

    func testRetainedPointerIsRequeuedAfterANewRuntimeSnapshot() throws {
        var queue = CharacterCommandQueue()
        let current = snapshot(revision: 11)
        let pointer = try XCTUnwrap(CharacterPointer(x: 0.3, y: 0.7))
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
        XCTAssertEqual(queue.nextCommand(), .pointer(pointer))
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

    private func snapshot(revision: UInt64) -> CharacterSnapshot {
        CharacterSnapshot(
            revision: revision,
            mode: .ready,
            isStreaming: false,
            hasActiveTool: false,
            reducedMotion: false,
            renderPolicy: .active,
            avatar: .female,
            scale: .medium,
            panelSide: nil
        )
    }

    private func event(sequence: UInt64) -> CharacterEvent {
        CharacterEvent(
            sequence: sequence,
            importance: .normal,
            kind: .turnCompleted(.standard)
        )
    }
}
