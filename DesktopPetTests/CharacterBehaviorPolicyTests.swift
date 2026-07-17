import XCTest
@testable import DesktopPet

final class CharacterBehaviorPolicyTests: XCTestCase {
    func testIntentPriorityAndSemanticPresentation() {
        let approval = request(.integer(1), kind: .approval)
        let input = request(.integer(2), kind: .input)

        assertDecision(
            snapshot(health: .needsAttention, requests: [input, approval]),
            rendererFailed: true,
            equals: decision(.error, .concerned, attention: .speechBubble)
        )
        assertDecision(
            snapshot(health: .error("Session failed"), requests: [approval]),
            equals: decision(.error, .concerned, attention: .speechBubble)
        )
        assertDecision(
            snapshot(health: .needsAttention, requests: [input, approval]),
            equals: decision(
                .waitingForApproval,
                .concerned,
                attention: .speechBubble,
                requestID: approval.id
            )
        )
        assertDecision(
            snapshot(health: .needsInput, requests: [input]),
            equals: decision(
                .waitingForInput,
                .curious,
                attention: .speechBubble,
                requestID: input.id
            )
        )
        assertDecision(
            snapshot(health: .needsFolder),
            equals: decision(.waitingForInput, .curious, attention: .speechBubble)
        )
        assertDecision(
            snapshot(health: .offline),
            equals: decision(.offline, .neutral, attention: .none)
        )
        assertDecision(
            snapshot(health: .unknown),
            equals: decision(.connecting, .curious, attention: .controlsPanel)
        )
        assertDecision(
            snapshot(health: .working, isTurnActive: true),
            diff: diff(responseAppend: "Hello"),
            equals: decision(
                .speaking,
                .pleased,
                speaking: true,
                attention: .speechBubble
            )
        )
        assertDecision(
            snapshot(health: .working, isTurnActive: true),
            equals: decision(.working, .focused, attention: .controlsPanel)
        )
        assertDecision(
            snapshot(health: .ready),
            equals: decision(.ready, .neutral, attention: .cursor)
        )
    }

    func testApprovalWinsInputAndTargetsOldestApproval() {
        let firstInput = request(.integer(1), kind: .input)
        let firstApproval = request(.integer(2), kind: .approval)
        let laterApproval = request(.integer(3), kind: .approval)

        let result = CharacterBehaviorPolicy.evaluate(
            snapshot: snapshot(
                health: .needsAttention,
                requests: [firstInput, firstApproval, laterApproval]
            )
        )

        XCTAssertEqual(result.targetRequestID, firstApproval.id)
        XCTAssertEqual(result.intent.base, .waitingForApproval)
    }

    func testErrorAndActionableStatesInterruptReactions() {
        let terminal = diff(terminalReaction: .success)

        XCTAssertEqual(
            CharacterBehaviorPolicy.evaluate(
                snapshot: snapshot(health: .error("Failed")),
                diff: terminal
            ).reaction,
            .interrupt
        )
        XCTAssertEqual(
            CharacterBehaviorPolicy.evaluate(
                snapshot: snapshot(
                    health: .needsApproval,
                    requests: [request(.integer(1), kind: .approval)]
                ),
                diff: terminal
            ).reaction,
            .interrupt
        )
    }

    func testTerminalReactionReplacesAcknowledgement() {
        let change = diff(
            startedTools: [tool()],
            terminalReaction: .interruption
        )

        XCTAssertEqual(
            CharacterBehaviorPolicy.evaluate(
                snapshot: snapshot(health: .ready),
                diff: change
            ).reaction,
            .replace(.interruption)
        )
    }

    func testNewToolAcknowledgesAndSelectionChangeInterruptsStaleReaction() {
        XCTAssertEqual(
            CharacterBehaviorPolicy.evaluate(
                snapshot: snapshot(health: .working, isTurnActive: true),
                diff: diff(startedTools: [tool()])
            ).reaction,
            .replace(.acknowledge)
        )
        XCTAssertEqual(
            CharacterBehaviorPolicy.evaluate(
                snapshot: snapshot(health: .ready),
                diff: diff(selectionChanged: true, terminalReaction: .success)
            ).reaction,
            .interrupt
        )
    }

    private func assertDecision(
        _ snapshot: CharacterSourceSnapshot,
        diff: CharacterSnapshotDiff? = nil,
        rendererFailed: Bool = false,
        equals expected: CharacterBehaviorDecision,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(
            CharacterBehaviorPolicy.evaluate(
                snapshot: snapshot,
                diff: diff,
                rendererFailed: rendererFailed
            ),
            expected,
            file: file,
            line: line
        )
    }

    private func decision(
        _ base: CharacterBaseState,
        _ mood: CharacterMood,
        speaking: Bool = false,
        attention: CharacterAttentionMode,
        requestID: RPCID? = nil
    ) -> CharacterBehaviorDecision {
        CharacterBehaviorDecision(
            intent: CharacterIntent(
                base: base,
                mood: mood,
                speaking: speaking,
                attention: attention
            ),
            targetRequestID: requestID,
            reaction: base == .error
                || base == .waitingForApproval
                || base == .waitingForInput
                ? .interrupt
                : .none
        )
    }

    private func snapshot(
        health: PetHealthState,
        isTurnActive: Bool = false,
        requests: [CharacterRequestSummary] = []
    ) -> CharacterSourceSnapshot {
        CharacterSourceSnapshot(
            selectionGeneration: 1,
            connectionState: health == .offline ? .disconnected : .connected,
            healthState: health,
            threadID: "thread-1",
            activeTurnID: isTurnActive ? "turn-1" : nil,
            petOwnedTurnID: isTurnActive ? "turn-1" : nil,
            isTurnActive: isTurnActive,
            responseText: "",
            tools: [],
            requests: requests,
            terminalTurnID: nil,
            turnStatus: nil,
            visibleError: {
                if case let .error(message) = health { return message }
                return nil
            }()
        )
    }

    private func diff(
        selectionChanged: Bool = false,
        responseAppend: String? = nil,
        startedTools: [CharacterToolActivitySummary] = [],
        terminalReaction: CharacterReaction? = nil
    ) -> CharacterSnapshotDiff {
        CharacterSnapshotDiff(
            selectionChanged: selectionChanged,
            responseAppend: responseAppend,
            responseReset: false,
            startedTools: startedTools,
            completedTools: [],
            appearedRequests: [],
            resolvedRequestIDs: [],
            terminalReaction: terminalReaction,
            errorChanged: false
        )
    }

    private func request(
        _ id: RPCID,
        kind: CharacterRequestSummary.Kind
    ) -> CharacterRequestSummary {
        CharacterRequestSummary(id: id, kind: kind, isResponding: false)
    }

    private func tool() -> CharacterToolActivitySummary {
        CharacterToolActivitySummary(
            id: ToolActivityIdentity(turnID: "turn-1", itemID: "item-1"),
            kind: .command,
            isComplete: false
        )
    }
}
