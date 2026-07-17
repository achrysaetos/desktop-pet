import XCTest
@testable import DesktopPet

@MainActor
final class CharacterBehaviorCoordinatorTests: XCTestCase {
    func testSpeechDeadlinesResetInactivityWithoutLosingBubbleExpiry() {
        var deadlines = CharacterSpeechEvaluationDeadlines()

        deadlines.update(
            diff: diff(responseAppend: "partial"),
            directive: .none,
            now: 1
        )
        XCTAssertEqual(deadlines.inactivity, 1.5)

        deadlines.update(
            diff: diff(responseAppend: " update"),
            directive: .present(
                CharacterSpeechBubble(
                    text: "Working on it",
                    target: .response,
                    isPersistent: false,
                    dwell: 3
                )
            ),
            now: 1.4
        )

        XCTAssertEqual(deadlines.inactivity, 1.9)
        XCTAssertEqual(deadlines.bubbleExpiry, 4.4)
    }

    func testCoordinatorEmitsDeduplicatedIntentIncreasingReactionsAndSpeech() {
        let coordinator = CharacterBehaviorCoordinator(automaticScheduling: false)
        var intents: [CharacterIntent] = []
        var reactions: [CharacterReactionRequest] = []
        var speech: [CharacterSpeechDirective] = []
        coordinator.onIntent = { intents.append($0) }
        coordinator.onReaction = { reactions.append($0) }
        coordinator.onSpeech = { speech.append($0) }

        let ready = snapshot(health: .ready)
        coordinator.update(snapshot: ready, now: 0, ambient: .greeting)
        coordinator.update(snapshot: ready, now: 0.1)

        XCTAssertEqual(intents.map(\.base), [.ready])
        XCTAssertEqual(speech.compactMap(\.presentedText), ["Hello!"])

        coordinator.react(.click)
        coordinator.react(.rejection)
        XCTAssertEqual(reactions.map(\.reaction), [.click, .rejection])
        XCTAssertEqual(reactions.map(\.sequence), [1, 2])
    }

    func testRendererFailureOverridesSessionAndClearingRestoresIntent() {
        let coordinator = CharacterBehaviorCoordinator(automaticScheduling: false)
        var intents: [CharacterIntent] = []
        coordinator.onIntent = { intents.append($0) }
        let ready = snapshot(health: .ready)

        coordinator.update(snapshot: ready, now: 0)
        coordinator.setRendererFailed(true, now: 1)
        coordinator.setRendererFailed(false, now: 2)

        XCTAssertEqual(intents.map(\.base), [.ready, .error, .ready])
    }

    func testActionableAndErrorIntentsSuppressDirectReactionsUntilCleared() {
        let coordinator = CharacterBehaviorCoordinator(automaticScheduling: false)
        var reactions: [CharacterReaction] = []
        coordinator.onReaction = { reactions.append($0.reaction) }
        let approval = CharacterRequestSummary(
            id: .integer(1),
            kind: .approval,
            isResponding: false
        )

        coordinator.update(
            snapshot: snapshot(
                health: .needsAttention,
                requests: [approval]
            ),
            now: 0
        )
        coordinator.react(.click)
        coordinator.react(.pet)
        coordinator.react(.playfulDanceArms)
        XCTAssertTrue(reactions.isEmpty)

        coordinator.update(snapshot: snapshot(health: .ready), now: 1)
        coordinator.react(.rejection)
        XCTAssertEqual(reactions, [.rejection])

        coordinator.setRendererFailed(true, now: 2)
        coordinator.react(.click)
        XCTAssertEqual(reactions, [.rejection])
    }

    func testSelectionChangeDismissesPriorSpeechAndDropsStaleState() {
        let coordinator = CharacterBehaviorCoordinator(automaticScheduling: false)
        var directives: [CharacterSpeechDirective] = []
        coordinator.onSpeech = { directives.append($0) }

        coordinator.update(snapshot: snapshot(generation: 1, health: .working), now: 0)
        coordinator.update(
            snapshot: snapshot(generation: 1, health: .working, response: "Old response."),
            now: 0.05
        )
        coordinator.update(
            snapshot: snapshot(generation: 2, health: .ready),
            now: 0.1
        )

        XCTAssertEqual(directives.last, .dismiss)
    }

    private func snapshot(
        generation: Int = 1,
        health: PetHealthState,
        response: String = "",
        requests: [CharacterRequestSummary] = []
    ) -> CharacterSourceSnapshot {
        CharacterSourceSnapshot(
            selectionGeneration: generation,
            connectionState: .connected,
            healthState: health,
            threadID: "thread-1",
            activeTurnID: health == .working ? "turn-1" : nil,
            petOwnedTurnID: health == .working ? "turn-1" : nil,
            isTurnActive: health == .working,
            responseText: response,
            tools: [],
            requests: requests,
            terminalTurnID: nil,
            turnStatus: nil,
            visibleError: nil
        )
    }

    private func diff(responseAppend: String?) -> CharacterSnapshotDiff {
        CharacterSnapshotDiff(
            selectionChanged: false,
            responseAppend: responseAppend,
            responseReset: false,
            startedTools: [],
            completedTools: [],
            appearedRequests: [],
            resolvedRequestIDs: [],
            terminalReaction: nil,
            errorChanged: false
        )
    }
}

private extension CharacterSpeechDirective {
    var presentedText: String? {
        guard case let .present(bubble) = self else { return nil }
        return bubble.text
    }
}
