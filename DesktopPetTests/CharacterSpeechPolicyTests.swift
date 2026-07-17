import XCTest
@testable import DesktopPet

final class CharacterSpeechPolicyTests: XCTestCase {
    func testQuietVisibilityKeepsPersistentRequestsAndErrorsOnly() {
        let request = CharacterSpeechBubble(
            text: "Approval needed",
            target: .request(.integer(1)),
            isPersistent: true,
            dwell: 0
        )
        let error = CharacterSpeechBubble(
            text: "Something went wrong",
            target: .error,
            isPersistent: true,
            dwell: 0
        )
        let response = CharacterSpeechBubble(
            text: "Done.",
            target: .response,
            isPersistent: false,
            dwell: 3
        )
        let tool = CharacterSpeechBubble(
            text: "Working…",
            target: .tool(ToolActivityIdentity(turnID: "turn-1", itemID: "tool-1")),
            isPersistent: false,
            dwell: 3
        )

        XCTAssertTrue(CharacterSpeechVisibilityPolicy.shouldShow(
            request,
            showsResponsePreviews: false,
            showsNonActionableBubbles: false,
            quietMode: true
        ))
        XCTAssertTrue(CharacterSpeechVisibilityPolicy.shouldShow(
            error,
            showsResponsePreviews: false,
            showsNonActionableBubbles: false,
            quietMode: true
        ))
        XCTAssertFalse(CharacterSpeechVisibilityPolicy.shouldShow(
            response,
            showsResponsePreviews: true,
            showsNonActionableBubbles: true,
            quietMode: true
        ))
        XCTAssertFalse(CharacterSpeechVisibilityPolicy.shouldShow(
            tool,
            showsResponsePreviews: true,
            showsNonActionableBubbles: true,
            quietMode: true
        ))
    }

    func testPriorityIsActionableErrorConversationToolThenAmbient() {
        let actionable = request(.integer(7), kind: .approval)
        let rawError = "secret /Users/example/private.txt"
        let input = speechInput(
            snapshot: snapshot(
                responseText: "A response is ready.",
                requests: [actionable],
                visibleError: rawError
            ),
            diff: diff(
                responseAppend: "A response is ready.",
                startedTools: [tool(kind: .fileChange)]
            ),
            ambient: .greeting
        )

        let first = CharacterSpeechPolicy.reduce(
            state: .initial,
            input: input,
            now: 0
        )
        let bubble = presented(first)

        XCTAssertEqual(bubble.target, .request(actionable.id))
        XCTAssertTrue(bubble.isPersistent)
        XCTAssertFalse(bubble.text.contains("7"))
        XCTAssertFalse(bubble.text.contains(rawError))

        let withoutRequest = CharacterSpeechPolicy.reduce(
            state: first.state,
            input: speechInput(
                snapshot: snapshot(
                    responseText: "A response is ready.",
                    visibleError: rawError
                )
            ),
            now: 0.1
        )

        XCTAssertEqual(presented(withoutRequest).target, .error)
        XCTAssertFalse(presented(withoutRequest).text.contains(rawError))
    }

    func testInputAndApprovalUsePrivacySafeGenericText() {
        let approval = CharacterSpeechPolicy.reduce(
            state: .initial,
            input: speechInput(
                snapshot: snapshot(
                    requests: [request(.string("raw command"), kind: .approval)]
                )
            ),
            now: 0
        )
        let input = CharacterSpeechPolicy.reduce(
            state: .initial,
            input: speechInput(
                snapshot: snapshot(
                    requests: [request(.string("raw question"), kind: .input)]
                )
            ),
            now: 0
        )

        XCTAssertEqual(presented(approval).text, "I need your approval to continue.")
        XCTAssertEqual(presented(input).text, "I need your input to continue.")
        XCTAssertTrue(presented(approval).isPersistent)
        XCTAssertTrue(presented(input).isPersistent)
    }

    func testConversationWaitsForBoundaryOrFiveHundredMilliseconds() {
        let partial = CharacterSpeechPolicy.reduce(
            state: .initial,
            input: speechInput(
                snapshot: snapshot(responseText: "Still thinking"),
                diff: diff(responseAppend: "Still thinking")
            ),
            now: 10
        )
        XCTAssertEqual(partial.directive, .none)

        let early = CharacterSpeechPolicy.reduce(
            state: partial.state,
            input: speechInput(snapshot: snapshot(responseText: "Still thinking")),
            now: 10.499
        )
        XCTAssertEqual(early.directive, .none)

        let inactive = CharacterSpeechPolicy.reduce(
            state: early.state,
            input: speechInput(snapshot: snapshot(responseText: "Still thinking")),
            now: 10.5
        )
        XCTAssertEqual(presented(inactive).text, "Still thinking")

        let sentence = CharacterSpeechPolicy.reduce(
            state: .initial,
            input: speechInput(
                snapshot: snapshot(responseText: "Finished one thought!"),
                diff: diff(responseAppend: "Finished one thought!")
            ),
            now: 20
        )
        XCTAssertEqual(presented(sentence).target, .response)

        let newline = CharacterSpeechPolicy.reduce(
            state: .initial,
            input: speechInput(
                snapshot: snapshot(responseText: "First line\nSecond line"),
                diff: diff(responseAppend: "First line\nSecond line")
            ),
            now: 30
        )
        XCTAssertEqual(presented(newline).text, "First line Second line")
    }

    func testConversationNormalizesWhitespaceAndKeepsNewestGraphemes() {
        let old = String(repeating: "a", count: 25)
        let newest = String(repeating: "👩🏽‍💻", count: 180)
        let raw = "  \(old)\n\t\(newest)  .  "

        let transition = CharacterSpeechPolicy.reduce(
            state: .initial,
            input: speechInput(
                snapshot: snapshot(responseText: raw),
                diff: diff(responseAppend: raw)
            ),
            now: 0
        )
        let text = presented(transition).text

        XCTAssertEqual(text.count, 180)
        XCTAssertFalse(text.contains("\n"))
        XCTAssertFalse(text.contains("\t"))
        XCTAssertTrue(text.hasSuffix("."))
        XCTAssertFalse(text.hasPrefix(old))
    }

    func testConversationRedactsLocalPathsBeforePresentingPreview() {
        let raw = "Saved \"/Users/alice/Secret Project/client.key\", `/Users/alice/client secret.key`, file:///private/tmp/token.txt, ~/notes.txt, C:\\private\\token.txt, C:secret.txt, src/main.swift, .env, and client-secret.pem."

        let transition = CharacterSpeechPolicy.reduce(
            state: .initial,
            input: speechInput(
                snapshot: snapshot(responseText: raw),
                diff: diff(responseAppend: raw)
            ),
            now: 0
        )
        let text = presented(transition).text

        XCTAssertTrue(text.contains("[private path]"))
        XCTAssertFalse(text.contains("/Users"))
        XCTAssertFalse(text.contains("Secret Project"))
        XCTAssertFalse(text.contains("file:///"))
        XCTAssertFalse(text.contains("/private"))
        XCTAssertFalse(text.contains("~/"))
        XCTAssertFalse(text.contains("C:\\"))
        XCTAssertFalse(text.contains("token.txt"))
        XCTAssertFalse(text.contains("src/main.swift"))
        XCTAssertFalse(text.contains("secret.key"))
        XCTAssertFalse(text.contains("C:secret.txt"))
        XCTAssertFalse(text.contains(".env"))
        XCTAssertFalse(text.contains("client-secret.pem"))
    }

    func testDwellUsesCharacterCountAndIsClamped() {
        XCTAssertEqual(CharacterSpeechPolicy.dwell(forCharacterCount: 1), 3)
        XCTAssertEqual(CharacterSpeechPolicy.dwell(forCharacterCount: 72), 5)
        XCTAssertEqual(CharacterSpeechPolicy.dwell(forCharacterCount: 500), 8)
    }

    func testErrorPersistsUntilCleared() {
        let error = CharacterSpeechPolicy.reduce(
            state: .initial,
            input: speechInput(snapshot: snapshot(visibleError: "Raw failure")),
            now: 0
        )
        XCTAssertTrue(presented(error).isPersistent)

        let cleared = CharacterSpeechPolicy.reduce(
            state: error.state,
            input: speechInput(snapshot: snapshot()),
            now: 1
        )
        XCTAssertEqual(cleared.directive, .dismiss)
    }

    func testToolTextIsGenericAndReplacementsAreRateLimited() {
        let firstTool = tool(itemID: "private-path", kind: .command)
        let first = CharacterSpeechPolicy.reduce(
            state: .initial,
            input: speechInput(
                snapshot: snapshot(),
                diff: diff(startedTools: [firstTool])
            ),
            now: 5
        )
        XCTAssertEqual(presented(first).text, "I’m working on that.")
        XCTAssertFalse(presented(first).text.contains("private-path"))

        let latestTool = tool(itemID: "secret-query", kind: .webSearch, complete: true)
        let limited = CharacterSpeechPolicy.reduce(
            state: first.state,
            input: speechInput(
                snapshot: snapshot(),
                diff: diff(completedTools: [latestTool])
            ),
            now: 6
        )
        XCTAssertEqual(limited.directive, .none)

        let stillLimited = CharacterSpeechPolicy.reduce(
            state: limited.state,
            input: speechInput(snapshot: snapshot()),
            now: 6.999
        )
        XCTAssertEqual(stillLimited.directive, .none)

        let replacement = CharacterSpeechPolicy.reduce(
            state: stillLimited.state,
            input: speechInput(snapshot: snapshot()),
            now: 7
        )
        XCTAssertEqual(presented(replacement).text, "I finished checking sources.")
        XCTAssertEqual(presented(replacement).target, .tool(latestTool.id))
        XCTAssertFalse(presented(replacement).text.contains("secret-query"))
    }

    func testConversationPreemptsToolAndAmbient() {
        let transition = CharacterSpeechPolicy.reduce(
            state: .initial,
            input: speechInput(
                snapshot: snapshot(responseText: "Here is the result."),
                diff: diff(
                    responseAppend: "Here is the result.",
                    startedTools: [tool()]
                ),
                ambient: .greeting
            ),
            now: 0
        )

        XCTAssertEqual(presented(transition).target, .response)
    }

    func testSelectionChangeClearsVisibleAndDeferredSpeechFromPriorSelection() {
        let visible = CharacterSpeechPolicy.reduce(
            state: .initial,
            input: speechInput(
                snapshot: snapshot(),
                diff: diff(startedTools: [tool(itemID: "old-visible")])
            ),
            now: 0
        )
        let deferred = CharacterSpeechPolicy.reduce(
            state: visible.state,
            input: speechInput(
                snapshot: snapshot(),
                diff: diff(startedTools: [tool(itemID: "old-deferred")])
            ),
            now: 1
        )

        let changed = CharacterSpeechPolicy.reduce(
            state: deferred.state,
            input: speechInput(
                snapshot: snapshot(),
                diff: diff(selectionChanged: true)
            ),
            now: 1.1
        )
        XCTAssertEqual(changed.directive, .dismiss)

        let later = CharacterSpeechPolicy.reduce(
            state: changed.state,
            input: speechInput(snapshot: snapshot()),
            now: 4
        )
        XCTAssertEqual(later.directive, .none)
    }

    private func presented(
        _ transition: CharacterSpeechTransition,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> CharacterSpeechBubble {
        guard case let .present(bubble) = transition.directive else {
            XCTFail("Expected a presented bubble", file: file, line: line)
            return CharacterSpeechBubble(
                text: "",
                target: .ambient,
                isPersistent: false,
                dwell: 0
            )
        }
        return bubble
    }

    private func speechInput(
        snapshot: CharacterSourceSnapshot,
        diff: CharacterSnapshotDiff? = nil,
        ambient: CharacterAmbientSpeech? = nil
    ) -> CharacterSpeechInput {
        CharacterSpeechInput(snapshot: snapshot, diff: diff, ambient: ambient)
    }

    private func snapshot(
        responseText: String = "",
        requests: [CharacterRequestSummary] = [],
        visibleError: String? = nil
    ) -> CharacterSourceSnapshot {
        CharacterSourceSnapshot(
            selectionGeneration: 1,
            connectionState: .connected,
            healthState: visibleError.map(PetHealthState.error) ?? .ready,
            threadID: "thread-1",
            activeTurnID: nil,
            petOwnedTurnID: nil,
            isTurnActive: false,
            responseText: responseText,
            tools: [],
            requests: requests,
            terminalTurnID: nil,
            turnStatus: nil,
            visibleError: visibleError
        )
    }

    private func diff(
        selectionChanged: Bool = false,
        responseAppend: String? = nil,
        startedTools: [CharacterToolActivitySummary] = [],
        completedTools: [CharacterToolActivitySummary] = []
    ) -> CharacterSnapshotDiff {
        CharacterSnapshotDiff(
            selectionChanged: selectionChanged,
            responseAppend: responseAppend,
            responseReset: false,
            startedTools: startedTools,
            completedTools: completedTools,
            appearedRequests: [],
            resolvedRequestIDs: [],
            terminalReaction: nil,
            errorChanged: false
        )
    }

    private func request(
        _ id: RPCID,
        kind: CharacterRequestSummary.Kind
    ) -> CharacterRequestSummary {
        CharacterRequestSummary(id: id, kind: kind, isResponding: false)
    }

    private func tool(
        itemID: String = "item-1",
        kind: CharacterToolActivityKind = .command,
        complete: Bool = false
    ) -> CharacterToolActivitySummary {
        CharacterToolActivitySummary(
            id: ToolActivityIdentity(turnID: "turn-1", itemID: itemID),
            kind: kind,
            isComplete: complete
        )
    }
}
