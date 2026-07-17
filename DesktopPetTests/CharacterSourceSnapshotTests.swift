import XCTest
@testable import DesktopPet

final class CharacterSourceSnapshotTests: XCTestCase {
    func testDiffFindsResponseAppendAndStableToolLifecycleChanges() {
        let first = tool(turnID: "turn-1", itemID: "item-1", complete: false)
        let second = tool(turnID: "turn-1", itemID: "item-2", complete: false)
        let previous = snapshot(responseText: "Hello", tools: [first])
        let current = snapshot(
            responseText: "Hello world",
            tools: [tool(turnID: "turn-1", itemID: "item-1", complete: true), second]
        )

        let diff = CharacterSourceSnapshot.diff(from: previous, to: current)

        XCTAssertEqual(diff.responseAppend, " world")
        XCTAssertFalse(diff.responseReset)
        XCTAssertEqual(diff.startedTools, [second])
        XCTAssertEqual(diff.completedTools, [current.tools[0]])
    }

    func testStableToolIdentityIncludesTurnAndItem() {
        let firstTurn = ToolActivityIdentity(turnID: "turn-1", itemID: "item-1")
        let secondTurn = ToolActivityIdentity(turnID: "turn-2", itemID: "item-1")

        XCTAssertNotEqual(firstTurn, secondTurn)
        XCTAssertEqual(Set([firstTurn, firstTurn, secondTurn]).count, 2)
    }

    func testDiffFindsRequestAppearanceAndResolutionByRPCIdentity() {
        let retained = request(.integer(1), kind: .approval)
        let resolved = request(.string("question"), kind: .input)
        let appeared = request(.integer(2), kind: .input)
        let previous = snapshot(requests: [retained, resolved])
        let current = snapshot(requests: [retained, appeared])

        let diff = CharacterSourceSnapshot.diff(from: previous, to: current)

        XCTAssertEqual(diff.appearedRequests, [appeared])
        XCTAssertEqual(diff.resolvedRequestIDs, [resolved.id])
    }

    func testOldestActionableRequestSkipsUnsupportedAndRespondingEntries() {
        let unsupported = request(.integer(1), kind: .unsupported)
        let responding = request(.integer(2), kind: .approval, isResponding: true)
        let olderInput = request(.integer(3), kind: .input)
        let approval = request(.integer(4), kind: .approval)
        let previous = snapshot(requests: [unsupported, responding])
        let current = snapshot(requests: [unsupported, responding, olderInput, approval])

        let diff = CharacterSourceSnapshot.diff(from: previous, to: current)

        XCTAssertEqual(current.oldestActionableRequest, approval)
        XCTAssertEqual(diff.appearedRequests, [olderInput, approval])
    }

    func testRequestSummaryClassifiesActionableAndRespondingRequests() {
        XCTAssertTrue(request(.integer(1), kind: .approval).isActionable)
        XCTAssertTrue(request(.integer(2), kind: .input).isActionable)
        XCTAssertFalse(request(.integer(3), kind: .unsupported).isActionable)
        XCTAssertFalse(request(.integer(4), kind: .approval, isResponding: true).isActionable)
    }

    func testSelectionChangeSuppressesStaleDeltasAndTerminalReaction() {
        let previous = snapshot(
            generation: 4,
            isTurnActive: true,
            responseText: "Old response",
            tools: [tool(turnID: "old", itemID: "item", complete: false)],
            requests: [request(.integer(1), kind: .approval)],
            visibleError: "Old error"
        )
        let current = snapshot(
            generation: 5,
            turnStatus: .completed,
            responseText: "New response",
            tools: [tool(turnID: "new", itemID: "item", complete: false)],
            requests: [request(.integer(2), kind: .input)],
            visibleError: "New error"
        )

        let diff = CharacterSourceSnapshot.diff(from: previous, to: current)

        XCTAssertTrue(diff.selectionChanged)
        XCTAssertNil(diff.responseAppend)
        XCTAssertFalse(diff.responseReset)
        XCTAssertTrue(diff.startedTools.isEmpty)
        XCTAssertTrue(diff.completedTools.isEmpty)
        XCTAssertTrue(diff.appearedRequests.isEmpty)
        XCTAssertTrue(diff.resolvedRequestIDs.isEmpty)
        XCTAssertNil(diff.terminalReaction)
        XCTAssertFalse(diff.errorChanged)
    }

    func testTerminalTurnMapsCompletionAndInterruptionToReactions() {
        let active = snapshot(isTurnActive: true)
        let completed = snapshot(terminalTurnID: "turn-1", turnStatus: .completed)
        let interrupted = snapshot(terminalTurnID: "turn-1", turnStatus: .interrupted)

        XCTAssertEqual(
            CharacterSourceSnapshot.diff(from: active, to: completed).terminalReaction,
            .success
        )
        XCTAssertEqual(
            CharacterSourceSnapshot.diff(from: active, to: interrupted).terminalReaction,
            .interruption
        )
    }

    func testTerminalReactionUsesNewTerminalIdentityInsteadOfAdjacentActivity() {
        let priorCompletion = snapshot(
            terminalTurnID: "turn-old",
            turnStatus: .completed
        )
        let laterIdleWithStaleStatus = snapshot(
            terminalTurnID: "turn-old",
            turnStatus: .completed
        )
        let newCompletionAfterIdle = snapshot(
            terminalTurnID: "turn-new",
            turnStatus: .completed
        )

        XCTAssertNil(
            CharacterSourceSnapshot.diff(
                from: priorCompletion,
                to: laterIdleWithStaleStatus
            ).terminalReaction
        )
        XCTAssertEqual(
            CharacterSourceSnapshot.diff(
                from: laterIdleWithStaleStatus,
                to: newCompletionAfterIdle
            ).terminalReaction,
            .success
        )
    }

    func testFailedTerminalEventChangesErrorWithoutReaction() {
        let idle = snapshot()
        let failed = snapshot(
            terminalTurnID: "turn-1",
            turnStatus: .failed,
            visibleError: "Turn failed"
        )

        let diff = CharacterSourceSnapshot.diff(from: idle, to: failed)

        XCTAssertNil(diff.terminalReaction)
        XCTAssertTrue(diff.errorChanged)
    }

    func testResponseReplacementIsResetRatherThanAppend() {
        let previous = snapshot(responseText: "Old response")
        let current = snapshot(responseText: "Replacement")

        let diff = CharacterSourceSnapshot.diff(from: previous, to: current)

        XCTAssertNil(diff.responseAppend)
        XCTAssertTrue(diff.responseReset)
    }

    private func snapshot(
        generation: Int = 1,
        isTurnActive: Bool = false,
        terminalTurnID: String? = nil,
        turnStatus: TurnStatus? = nil,
        responseText: String = "",
        tools: [CharacterToolActivitySummary] = [],
        requests: [CharacterRequestSummary] = [],
        visibleError: String? = nil
    ) -> CharacterSourceSnapshot {
        CharacterSourceSnapshot(
            selectionGeneration: generation,
            connectionState: .connected,
            healthState: .ready,
            threadID: "thread-1",
            activeTurnID: isTurnActive ? "turn-1" : nil,
            petOwnedTurnID: isTurnActive ? "turn-1" : nil,
            isTurnActive: isTurnActive,
            responseText: responseText,
            tools: tools,
            requests: requests,
            terminalTurnID: terminalTurnID,
            turnStatus: turnStatus,
            visibleError: visibleError
        )
    }

    private func tool(
        turnID: String,
        itemID: String,
        complete: Bool
    ) -> CharacterToolActivitySummary {
        CharacterToolActivitySummary(
            id: ToolActivityIdentity(turnID: turnID, itemID: itemID),
            kind: .command,
            isComplete: complete
        )
    }

    private func request(
        _ id: RPCID,
        kind: CharacterRequestSummary.Kind,
        isResponding: Bool = false
    ) -> CharacterRequestSummary {
        CharacterRequestSummary(id: id, kind: kind, isResponding: isResponding)
    }
}
