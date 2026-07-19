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
            now: { Date(timeIntervalSince1970: 100) },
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
        XCTAssertEqual(events[0].importance, .attention)
        XCTAssertEqual(events[0].kind, .requestArrived)
    }

    func testCompletionPolicyTracksOwnershipDurationCooldownAndAlternation() {
        let scheduler = ManualCharacterDebounceScheduler()
        var now = Date(timeIntervalSince1970: 1_000)
        var events: [CharacterEvent] = []
        var persisted: [CharacterCelebrationState] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            now: { now },
            celebrationState: CharacterCelebrationState(
                lastCelebrationTime: nil,
                nextDance: .arms
            ),
            persistCelebrationState: { persisted.append($0) },
            onSnapshot: { _ in },
            onEvent: { events.append($0) }
        )
        adapter.hydrate(presentation: state(), configuration: .default)

        adapter.update(
            presentation: state(health: .working, turnID: "pet-1", petOwnsTurn: true),
            configuration: .default
        )
        now.addTimeInterval(20)
        adapter.update(
            presentation: state(turnStatus: .completed),
            configuration: .default
        )
        adapter.update(
            presentation: state(turnStatus: .completed),
            configuration: .default
        )
        XCTAssertEqual(events.map(\.kind), [.turnCompleted(.celebrationArms)])
        XCTAssertEqual(persisted.last?.lastCelebrationTime, now)
        XCTAssertEqual(persisted.last?.nextDance, .snake)

        adapter.update(
            presentation: state(health: .working, turnID: "pet-2", petOwnsTurn: true),
            configuration: .default
        )
        now.addTimeInterval(20)
        adapter.update(presentation: state(turnStatus: .completed), configuration: .default)
        XCTAssertEqual(events.last?.kind, .turnCompleted(.standard))

        adapter.update(
            presentation: state(health: .working, turnID: "external-1", petOwnsTurn: false),
            configuration: .default
        )
        now.addTimeInterval(30)
        adapter.update(presentation: state(turnStatus: .completed), configuration: .default)
        XCTAssertEqual(events.last?.kind, .turnCompleted(.external))

        now.addTimeInterval(901)
        adapter.update(
            presentation: state(health: .working, turnID: "pet-3", petOwnsTurn: true),
            configuration: .default
        )
        now.addTimeInterval(20)
        adapter.update(presentation: state(turnStatus: .completed), configuration: .default)
        XCTAssertEqual(events.last?.kind, .turnCompleted(.celebrationSnake))
        XCTAssertEqual(persisted.last?.nextDance, .arms)
    }

    func testTerminalEventIsPublishedAfterItsAuthoritativeSnapshotConfiguration() {
        let scheduler = ManualCharacterDebounceScheduler()
        var callbacks: [String] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            now: { Date(timeIntervalSince1970: 100) },
            onSnapshot: { snapshot in
                callbacks.append("snapshot:\(snapshot.panelSide?.rawValue ?? "none")")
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
                panelSide: .right,
                dancing: true,
                temperament: alternateTemperament
            )
        )

        XCTAssertEqual(callbacks.count, 3)
        XCTAssertEqual(callbacks[0], "snapshot:right")
        XCTAssertTrue(callbacks[1].hasPrefix("event:turnCompleted"))
        XCTAssertEqual(callbacks[2], "event:requestArrived")
        XCTAssertTrue(adapter.snapshot?.dancing == true)
    }

    func testTemperamentOnlyChangeIncrementsRevisionBeforeTerminalAndRequestEvents() {
        let scheduler = ManualCharacterDebounceScheduler()
        var callbacks: [String] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            now: { Date(timeIntervalSince1970: 100) },
            onSnapshot: { snapshot in
                callbacks.append("snapshot:\(snapshot.revision):\(snapshot.temperament.seed)")
            },
            onEvent: { event in
                callbacks.append("event:\(event.kind)")
            }
        )
        adapter.hydrate(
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
                health: .working,
                turnStatus: .completed,
                requests: [
                    PetPresentationRequest(id: .integer(1), kind: .fileApproval),
                ]
            ),
            configuration: CharacterSnapshotConfiguration(
                reducedMotion: CharacterSnapshotConfiguration.default.reducedMotion,
                renderPolicy: CharacterSnapshotConfiguration.default.renderPolicy,
                avatar: CharacterSnapshotConfiguration.default.avatar,
                scale: CharacterSnapshotConfiguration.default.scale,
                panelSide: CharacterSnapshotConfiguration.default.panelSide,
                dancing: CharacterSnapshotConfiguration.default.dancing,
                temperament: alternateTemperament
            )
        )

        XCTAssertEqual(callbacks.count, 3)
        XCTAssertEqual(callbacks.first, "snapshot:1:11")
        XCTAssertTrue(callbacks.dropFirst().first?.hasPrefix("event:turnCompleted") == true)
        XCTAssertEqual(callbacks.last, "event:requestArrived")
        XCTAssertEqual(adapter.snapshot?.temperament, alternateTemperament)
    }

    func testTerminalKindsAndTaskReplacementAreDeduplicated() {
        let scheduler = ManualCharacterDebounceScheduler()
        var events: [CharacterEvent] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            now: { Date(timeIntervalSince1970: 100) },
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

    func testStreamingDebounceIsGenerationSafeAndReducedMotionIsOnlyAModifier() {
        let scheduler = ManualCharacterDebounceScheduler()
        var snapshots: [CharacterSnapshot] = []
        let adapter = CharacterStateAdapter(
            scheduler: scheduler,
            now: { Date(timeIntervalSince1970: 100) },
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
                scale: .large,
                panelSide: .right,
                temperament: alternateTemperament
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
                scale: .large,
                panelSide: .right,
                temperament: alternateTemperament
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

private let alternateTemperament = CharacterTemperament(
    vitality: 0.21,
    curiosity: 0.37,
    sociability: 0.63,
    expressiveness: 0.79,
    seed: 11
)

@MainActor
private final class ManualCharacterDebounceScheduler: CharacterDebounceScheduling {
    private var actions: [@MainActor () -> Void] = []
    private(set) var delays: [TimeInterval] = []

    func schedule(
        after delay: TimeInterval,
        action: @escaping @MainActor () -> Void
    ) -> any CharacterDebounceCancellation {
        delays.append(delay)
        actions.append(action)
        return ManualCharacterDebounceCancellation()
    }

    func fire(at index: Int) {
        actions[index]()
    }
}

private final class ManualCharacterDebounceCancellation: CharacterDebounceCancellation {
    func cancel() {}
}
