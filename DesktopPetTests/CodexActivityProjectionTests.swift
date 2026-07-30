import XCTest
@testable import DesktopPet

final class CodexActivityProjectionTests: XCTestCase {
    func testMapsCurrentThreadItemVocabularyToFixedNotes() {
        let cases: [(JSONValue, String)] = [
            (item("agentMessage", ["phase": .string("final_answer")]), "Responding…"),
            (item("agentMessage"), "Responding…"),
            (item("plan"), "Planning work…"),
            (item("reasoning"), "Analyzing the task…"),
            (
                item("commandExecution", [
                    "commandActions": .array([
                        .object(["type": .string("read")]),
                    ]),
                ]),
                "Reading files…"
            ),
            (
                item("commandExecution", [
                    "commandActions": .array([
                        .object(["type": .string("listFiles")]),
                    ]),
                ]),
                "Listing files…"
            ),
            (
                item("commandExecution", [
                    "commandActions": .array([
                        .object(["type": .string("search")]),
                    ]),
                ]),
                "Searching codebase…"
            ),
            (
                item("commandExecution", [
                    "commandActions": .array([
                        .object(["type": .string("read")]),
                        .object(["type": .string("search")]),
                    ]),
                ]),
                "Inspecting codebase…"
            ),
            (item("commandExecution"), "Running command…"),
            (item("fileChange"), "Editing file…"),
            (item("mcpToolCall"), "Using tool…"),
            (item("dynamicToolCall"), "Using tool…"),
            (
                item("collabAgentToolCall", ["tool": .string("spawnAgent")]),
                "Starting subagent…"
            ),
            (
                item("collabAgentToolCall", ["tool": .string("sendInput")]),
                "Updating subagent…"
            ),
            (
                item("collabAgentToolCall", ["tool": .string("resumeAgent")]),
                "Resuming subagent…"
            ),
            (
                item("collabAgentToolCall", ["tool": .string("wait")]),
                "Waiting for subagents…"
            ),
            (
                item("collabAgentToolCall", ["tool": .string("closeAgent")]),
                "Closing subagent…"
            ),
            (
                item("subAgentActivity", ["kind": .string("started")]),
                "Subagent started working…"
            ),
            (
                item("subAgentActivity", ["kind": .string("interacted")]),
                "Coordinating with subagent…"
            ),
            (
                item("subAgentActivity", ["kind": .string("interrupted")]),
                "Subagent interrupted…"
            ),
            (
                item("webSearch", [
                    "action": .object(["type": .string("search")]),
                ]),
                "Searching web…"
            ),
            (
                item("webSearch", [
                    "action": .object(["type": .string("openPage")]),
                ]),
                "Reading web page…"
            ),
            (
                item("webSearch", [
                    "action": .object(["type": .string("findInPage")]),
                ]),
                "Searching within web page…"
            ),
            (item("webSearch"), "Browsing web…"),
            (item("imageView"), "Inspecting image…"),
            (item("sleep"), "Waiting…"),
            (item("imageGeneration"), "Generating image…"),
            (item("enteredReviewMode"), "Starting review…"),
            (item("exitedReviewMode"), "Finishing review…"),
            (
                item("contextCompaction"),
                "Summarizing conversation context…"
            ),
            (item("futureItem"), "Working…"),
        ]

        for (payload, expected) in cases {
            var projection = CodexActivityProjection()
            projection.start(payload)
            XCTAssertEqual(projection.text, expected, "\(payload)")
            XCTAssertEqual(
                projection.activeItemCount,
                payload["type"]?.stringValue == "agentMessage" ? 0 : 1,
                "\(payload)"
            )
        }
    }

    func testUserAndHookItemsDoNotCreateActivity() {
        for type in ["userMessage", "hookPrompt"] {
            var projection = CodexActivityProjection()
            projection.start(item(type))
            XCTAssertEqual(projection.text, "")
            XCTAssertEqual(projection.activeItemCount, 0)
        }
    }

    func testNewestActiveItemWinsAndCompletionRevealsPreviousOperation() {
        var projection = CodexActivityProjection()
        let command = item("commandExecution", [
            "commandActions": .array([
                .object(["type": .string("read")]),
            ]),
        ])
        let edit = item("fileChange", ["id": .string("edit")])

        projection.start(command)
        projection.start(edit)
        XCTAssertEqual(projection.text, "Editing file…")

        projection.complete(edit)
        XCTAssertEqual(projection.text, "Reading files…")
    }

    func testCommentaryAndReasoningUseBoundedUserFacingText() {
        var commentary = CodexActivityProjection()
        commentary.start(item("agentMessage", [
            "phase": .string("commentary"),
            "text": .string("Checking\n  the code"),
        ]))
        XCTAssertEqual(commentary.text, "Checking the code")
        XCTAssertTrue(commentary.appendAgentMessageDelta(
            itemID: "item-agentMessage-2",
            delta: " now"
        ))
        XCTAssertEqual(commentary.text, "Checking the code now")

        var reasoning = CodexActivityProjection()
        reasoning.start(item("reasoning"))
        reasoning.appendReasoningSummaryDelta(
            itemID: "item-reasoning-0",
            delta: "Comparing\n implementations"
        )
        XCTAssertEqual(reasoning.text, "Comparing implementations")
    }

    func testFinalAndUnknownAgentMessagesRemainResponseEligible() {
        var final = CodexActivityProjection()
        final.start(item("agentMessage", [
            "phase": .string("final_answer"),
        ]))
        XCTAssertFalse(final.appendAgentMessageDelta(
            itemID: "item-agentMessage-1",
            delta: "Answer"
        ))

        var unknown = CodexActivityProjection()
        unknown.start(item("agentMessage"))
        XCTAssertFalse(unknown.appendAgentMessageDelta(
            itemID: "item-agentMessage-0",
            delta: "Compatible answer"
        ))
    }

    func testCompletedNarrativePersistsUntilNewerActivityWithoutResurrection() {
        var projection = CodexActivityProjection()
        let commentary = item("agentMessage", [
            "phase": .string("commentary"),
            "text": .string("Checking structure"),
        ])
        let command = item("commandExecution", [
            "id": .string("command"),
            "commandActions": .array([
                .object(["type": .string("read")]),
            ]),
        ])

        projection.start(commentary)
        projection.complete(commentary)
        XCTAssertEqual(projection.text, "Checking structure")

        projection.start(command)
        XCTAssertEqual(projection.text, "Reading files…")
        projection.complete(command)
        XCTAssertEqual(projection.text, "")
    }

    func testNarrativeIsOneLineAndAtMost512UTF8Bytes() {
        var projection = CodexActivityProjection()
        projection.start(item("reasoning"))
        projection.appendReasoningSummaryDelta(
            itemID: "item-reasoning-0",
            delta: String(repeating: "é \n", count: 400)
        )

        XCTAssertLessThanOrEqual(
            projection.text.utf8.count,
            CodexActivityProjection.textByteLimit
        )
        XCTAssertFalse(projection.text.contains("\n"))
        XCTAssertTrue(projection.text.hasSuffix("…"))
    }

    func testRawOperationalFieldsNeverEnterDisplayText() {
        var projection = CodexActivityProjection()
        projection.start(item("mcpToolCall", [
            "tool": .string("private_tool"),
            "arguments": .string("SECRET_TOKEN"),
            "server": .string("/private/server"),
        ]))
        XCTAssertEqual(projection.text, "Using tool…")

        projection.start(item("fileChange", [
            "changes": .array([
                .object(["path": .string("/Users/private/file.swift")]),
            ]),
        ]))
        XCTAssertEqual(projection.text, "Editing file…")
    }

    private func item(
        _ type: String,
        _ fields: [String: JSONValue] = [:]
    ) -> JSONValue {
        var object = fields
        if object["id"] == nil {
            object["id"] = .string("item-\(type)-\(fields.count)")
        }
        object["type"] = .string(type)
        return .object(object)
    }
}
