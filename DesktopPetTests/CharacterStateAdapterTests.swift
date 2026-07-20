import XCTest
@testable import DesktopPet

@MainActor
final class CharacterStateAdapterTests: XCTestCase {
    func testHydrationAndNewRuntimeAreSilentWhileNewRequestsEmitOnce() {
        let scheduler = ManualCharacterDebounceScheduler()
        var events: [CharacterEvent] = []
        var snapshots: [CharacterSnapshot] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            onSnapshot: { snapshots.append($0) },
            onEvent: { events.append($0) }
        )
        let approval = PetPresentationRequest(id: .integer(1), kind: .commandApproval)
        let input = PetPresentationRequest(id: .string("question"), kind: .userInput)

        adapter.hydrate(
            presentation: state(health: .needsApproval, requests: [approval]),
            configuration: .default
        )
        adapter.update(
            presentation: state(health: .needsApproval, requests: [approval]),
            configuration: .default
        )
        adapter.runtimeBecameReady(
            presentation: state(health: .needsApproval, requests: [approval]),
            configuration: .default
        )
        XCTAssertTrue(events.isEmpty)
        XCTAssertEqual(snapshots.last?.mode, .needsApproval)

        adapter.update(
            presentation: state(health: .needsAttention, requests: [approval, input]),
            configuration: .default
        )
        adapter.update(
            presentation: state(health: .needsAttention, requests: [approval, input]),
            configuration: .default
        )

        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events[0].sequence, 0)
        XCTAssertEqual(events[0].contextEpoch, 0)
        XCTAssertEqual(events[0].importance, .attention)
        XCTAssertEqual(events[0].kind, .requestArrived)
    }

    func testTaskContextEpochStartsAtZeroIncrementsAndRecoveryReusesIt() {
        let scheduler = ManualCharacterDebounceScheduler()
        var snapshots: [CharacterSnapshot] = []
        var events: [CharacterEvent] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            nowMilliseconds: { 42 },
            onSnapshot: { snapshots.append($0) },
            onEvent: { events.append($0) }
        )
        let initialRequest = PetPresentationRequest(id: .integer(1), kind: .commandApproval)
        adapter.hydrate(
            presentation: state(taskID: "task-1", requests: [initialRequest]),
            configuration: .default
        )
        XCTAssertEqual(snapshots.last?.contextEpoch, 0)

        adapter.runtimeBecameReady(
            presentation: state(taskID: "task-1", requests: [initialRequest]),
            configuration: .default
        )
        XCTAssertEqual(snapshots.last?.contextEpoch, 0)

        adapter.update(
            presentation: state(
                taskID: "task-2",
                requests: [PetPresentationRequest(id: .integer(2), kind: .fileApproval)]
            ),
            configuration: .default
        )
        XCTAssertEqual(snapshots.last?.contextEpoch, 1)
        XCTAssertTrue(events.isEmpty)

        adapter.update(
            presentation: state(
                taskID: "task-2",
                requests: [
                    PetPresentationRequest(id: .integer(2), kind: .fileApproval),
                    PetPresentationRequest(id: .integer(3), kind: .userInput),
                ]
            ),
            configuration: .default
        )
        XCTAssertEqual(events.last?.contextEpoch, 1)
        XCTAssertEqual(events.last?.occurredAtMilliseconds, 42)
    }

    func testRemovedRequestCanEmitAgainWhenReintroduced() {
        var events: [CharacterEvent] = []
        let adapter = CharacterStateAdapter(
            scheduler: ManualCharacterDebounceScheduler(),
            nowMilliseconds: { 9 },
            onSnapshot: { _ in },
            onEvent: { events.append($0) }
        )
        let request = PetPresentationRequest(id: .string("request"), kind: .userInput)
        adapter.hydrate(presentation: state(), configuration: .default)
        adapter.update(presentation: state(requests: [request]), configuration: .default)
        adapter.update(presentation: state(requests: []), configuration: .default)
        adapter.update(presentation: state(requests: [request]), configuration: .default)

        XCTAssertEqual(events.map(\.kind), [.requestArrived, .requestArrived])
        XCTAssertEqual(events.map(\.occurredAtMilliseconds), [9, 9])
    }

    func testCompletionPolicyClassifiesPetOwnedAndExternalTurnsWithoutCelebrationState() {
        let scheduler = ManualCharacterDebounceScheduler()
        var events: [CharacterEvent] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            onSnapshot: { _ in },
            onEvent: { events.append($0) }
        )
        adapter.hydrate(presentation: state(), configuration: .default)

        adapter.update(
            presentation: state(health: .working, turnID: "pet-1", petOwnsTurn: true),
            configuration: .default
        )
        adapter.update(
            presentation: state(turnStatus: .completed),
            configuration: .default
        )
        XCTAssertEqual(events.map(\.kind), [.turnCompleted(.standard)])

        adapter.update(
            presentation: state(health: .working, turnID: "pet-2", petOwnsTurn: true),
            configuration: .default
        )
        adapter.update(presentation: state(turnStatus: .completed), configuration: .default)
        XCTAssertEqual(events.last?.kind, .turnCompleted(.standard))

        adapter.update(
            presentation: state(health: .working, turnID: "external-1", petOwnsTurn: false),
            configuration: .default
        )
        adapter.update(presentation: state(turnStatus: .completed), configuration: .default)
        XCTAssertEqual(events.last?.kind, .turnCompleted(.external))
    }

    func testTerminalEventIsPublishedAfterItsAuthoritativeSnapshotConfiguration() {
        let scheduler = ManualCharacterDebounceScheduler()
        var callbacks: [String] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            onSnapshot: { snapshot in
                callbacks.append("snapshot:\(snapshot.panelTarget?.x ?? -1)")
            },
            onEvent: { event in
                callbacks.append("event:\(event.kind)")
            }
        )
        adapter.hydrate(presentation: state(), configuration: .default)
        adapter.update(
            presentation: state(
                health: .working,
                turnID: "turn-1",
                petOwnsTurn: true
            ),
            configuration: .default
        )
        callbacks.removeAll()

        adapter.update(
            presentation: state(
                health: .needsAttention,
                turnStatus: .completed,
                requests: [
                    PetPresentationRequest(id: .integer(1), kind: .fileApproval),
                ]
            ),
            configuration: CharacterSnapshotConfiguration(
                reducedMotion: false,
                renderPolicy: .active,
                avatar: .female,
                scale: .medium,
                panelTarget: CharacterPanelTarget(x: 1, y: 0.5)
            )
        )

        XCTAssertEqual(callbacks.count, 3)
        XCTAssertEqual(callbacks[0], "snapshot:1.0")
        XCTAssertTrue(callbacks[1].hasPrefix("event:turnCompleted"))
        XCTAssertEqual(callbacks[2], "event:requestArrived")
        XCTAssertEqual(adapter.snapshot?.dancing, false)
    }

    func testNewRequestPublishesPanelTargetSnapshotBeforeRequestArrived() throws {
        let scheduler = ManualCharacterDebounceScheduler()
        var callbacks: [String] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            onSnapshot: { snapshot in
                let target = snapshot.panelTarget
                callbacks.append("snapshot:\(target?.x ?? -1),\(target?.y ?? -1)")
            },
            onEvent: { event in
                callbacks.append("event:\(event.kind)")
            }
        )
        adapter.hydrate(presentation: state(), configuration: .default)
        callbacks.removeAll()
        let target = try XCTUnwrap(CharacterPanelTarget(x: 1, y: 0.25))

        adapter.update(
            presentation: state(
                health: .needsApproval,
                requests: [PetPresentationRequest(id: .integer(1), kind: .fileApproval)]
            ),
            configuration: CharacterSnapshotConfiguration(
                reducedMotion: false,
                renderPolicy: .active,
                avatar: .female,
                scale: .medium,
                panelTarget: target
            )
        )

        XCTAssertEqual(callbacks, ["snapshot:1.0,0.25", "event:requestArrived"])
        XCTAssertEqual(adapter.snapshot?.panelTarget, target)
    }

    func testTerminalKindsAndTaskReplacementAreDeduplicated() {
        let scheduler = ManualCharacterDebounceScheduler()
        var events: [CharacterEvent] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            onSnapshot: { _ in },
            onEvent: { events.append($0) }
        )
        adapter.hydrate(presentation: state(), configuration: .default)

        adapter.update(
            presentation: state(health: .working, turnID: "turn-1", petOwnsTurn: true),
            configuration: .default
        )
        adapter.update(presentation: state(turnStatus: .interrupted), configuration: .default)
        adapter.update(presentation: state(turnStatus: .interrupted), configuration: .default)
        adapter.update(
            presentation: state(health: .working, turnID: "turn-1", petOwnsTurn: true),
            configuration: .default
        )
        adapter.update(presentation: state(turnStatus: .interrupted), configuration: .default)

        adapter.update(
            presentation: state(health: .working, turnID: "turn-2", petOwnsTurn: true),
            configuration: .default
        )
        adapter.update(presentation: state(turnStatus: .failed), configuration: .default)

        adapter.update(
            presentation: state(
                taskID: "task-2",
                turnStatus: .completed,
                requests: [PetPresentationRequest(id: .integer(9), kind: .fileApproval)]
            ),
            configuration: .default
        )

        XCTAssertEqual(events.map(\.kind), [.turnInterrupted, .turnFailed])
        XCTAssertEqual(events.map(\.importance), [.normal, .critical])
    }

    func testTerminalDedupeIsBoundedToTheLatestTurnLifecycle() {
        var events: [CharacterEvent] = []
        let adapter = CharacterStateAdapter(
            scheduler: ManualCharacterDebounceScheduler(),
            nowMilliseconds: { 1 },
            onSnapshot: { _ in },
            onEvent: { events.append($0) }
        )
        adapter.hydrate(presentation: state(), configuration: .default)

        for turnID in ["turn-a", "turn-b", "turn-a"] {
            adapter.update(
                presentation: state(health: .working, turnID: turnID, petOwnsTurn: true),
                configuration: .default
            )
            adapter.update(
                presentation: state(turnStatus: .completed),
                configuration: .default
            )
        }

        XCTAssertEqual(
            events.map(\.kind),
            [
                .turnCompleted(.standard),
                .turnCompleted(.standard),
                .turnCompleted(.standard),
            ]
        )
    }

    func testStreamingDebounceIsGenerationSafeAndReducedMotionIsOnlyAModifier() {
        let scheduler = ManualCharacterDebounceScheduler()
        var snapshots: [CharacterSnapshot] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            onSnapshot: { snapshots.append($0) },
            onEvent: { _ in }
        )
        adapter.hydrate(
            presentation: state(
                health: .working,
                turnID: "turn-1",
                petOwnsTurn: true,
                responseRevision: 0
            ),
            configuration: .default
        )

        adapter.update(
            presentation: state(
                health: .working,
                turnID: "turn-1",
                petOwnsTurn: true,
                responseRevision: 1
            ),
            configuration: CharacterSnapshotConfiguration(
                reducedMotion: true,
                renderPolicy: .idle,
                avatar: .male,
                scale: .large
            )
        )
        adapter.update(
            presentation: state(
                health: .working,
                turnID: "turn-1",
                petOwnsTurn: true,
                responseRevision: 2
            ),
            configuration: CharacterSnapshotConfiguration(
                reducedMotion: true,
                renderPolicy: .idle,
                avatar: .male,
                scale: .large
            )
        )

        XCTAssertEqual(scheduler.delays, [0.7, 0.7])
        XCTAssertTrue(snapshots.last?.isStreaming == true)
        XCTAssertEqual(snapshots.last?.reducedMotion, true)
        XCTAssertEqual(snapshots.last?.renderPolicy, .idle)
        scheduler.fire(at: 0)
        XCTAssertTrue(snapshots.last?.isStreaming == true)
        scheduler.fire(at: 1)
        XCTAssertFalse(snapshots.last?.isStreaming == true)
    }

    func testTaskReplacementClearsStreamingAndInvalidatesOldDebounce() throws {
        let scheduler = ManualCharacterDebounceScheduler()
        var snapshots: [CharacterSnapshot] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            onSnapshot: { snapshots.append($0) },
            onEvent: { _ in }
        )
        adapter.hydrate(
            presentation: state(
                health: .working,
                taskID: "task-1",
                turnID: "turn-1",
                petOwnsTurn: true,
                responseRevision: 0
            ),
            configuration: .default
        )
        adapter.update(
            presentation: state(
                health: .working,
                taskID: "task-1",
                turnID: "turn-1",
                petOwnsTurn: true,
                responseRevision: 1
            ),
            configuration: .default
        )
        XCTAssertEqual(snapshots.last?.isStreaming, true)
        XCTAssertEqual(scheduler.delays, [0.7])

        adapter.update(
            presentation: state(
                health: .working,
                taskID: "task-2",
                turnID: "turn-2",
                petOwnsTurn: true,
                responseRevision: 40
            ),
            configuration: .default
        )

        XCTAssertEqual(snapshots.last?.contextEpoch, 1)
        XCTAssertEqual(snapshots.last?.isStreaming, false)
        XCTAssertTrue(try XCTUnwrap(scheduler.cancellations.first).isCancelled)
        let snapshotCountAfterReplacement = snapshots.count
        scheduler.fire(at: 0)
        XCTAssertEqual(snapshots.count, snapshotCountAfterReplacement)

        adapter.update(
            presentation: state(
                health: .working,
                taskID: "task-2",
                turnID: "turn-2",
                petOwnsTurn: true,
                responseRevision: 41
            ),
            configuration: .default
        )
        XCTAssertEqual(snapshots.last?.isStreaming, true)
        scheduler.fire(at: 0)
        XCTAssertEqual(snapshots.last?.isStreaming, true)
        scheduler.fire(at: 1)
        XCTAssertEqual(snapshots.last?.isStreaming, false)
    }

    private func state(
        health: PetPresentationHealth = .ready,
        taskID: String? = "task-1",
        turnID: String? = nil,
        petOwnsTurn: Bool = false,
        turnStatus: PetPresentationTurnStatus? = nil,
        responseRevision: UInt64 = 0,
        activeToolCount: Int = 0,
        requests: [PetPresentationRequest] = []
    ) -> PetPresentationState {
        PetPresentationState(
            health: health,
            taskID: taskID,
            turnID: turnID,
            petOwnsTurn: petOwnsTurn,
            turnStatus: turnStatus,
            responseRevision: responseRevision,
            activeToolCount: activeToolCount,
            pendingAttentionRequests: requests
        )
    }
}

@MainActor
private final class ManualCharacterDebounceScheduler: CharacterDebounceScheduling {
    private var actions: [@MainActor () -> Void] = []
    private(set) var delays: [TimeInterval] = []
    private(set) var cancellations: [ManualCharacterDebounceCancellation] = []

    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) -> any CharacterDebounceCancellation {
        let cancellation = ManualCharacterDebounceCancellation()
        delays.append(delay)
        actions.append(action)
        cancellations.append(cancellation)
        return cancellation
    }

    func fire(at index: Int) {
        actions[index]()
    }
}

private final class ManualCharacterDebounceCancellation: CharacterDebounceCancellation {
    private(set) var isCancelled = false

    func cancel() {
        isCancelled = true
    }
}
