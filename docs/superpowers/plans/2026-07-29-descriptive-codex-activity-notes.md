# Descriptive Codex Activity Notes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace generic busy labels with bounded descriptions of the current
Codex activity while retaining `Thinking…` and `Working…` as fallbacks.

**Architecture:** Add one value-type `CodexActivityProjection` beside
`PetSession`. It maps existing thread-item payloads and the one missing
reasoning-summary notification into a transient activity string. Keep the text
outside `PetPresentationState`; publish only a revision and active-item count,
then let the existing conversation projection read the text through a closure
just as it already reads response text.

**Tech Stack:** Swift 6, Foundation, Combine, AppKit, SwiftUI, XCTest, command-line `xcodebuild`

## Global Constraints

- Never launch the Xcode GUI; command-line `xcodebuild` is allowed.
- Add no package, framework, timer, history, setting, panel, or persisted state.
- Dynamic text is limited to commentary-phase agent messages and user-facing
  reasoning-summary deltas.
- Normalize dynamic text to one line and at most 512 UTF-8 bytes, including the
  trailing `…` when truncated.
- Never interpolate commands, paths, arguments, diffs, output, URLs, queries,
  prompts, errors, raw reasoning, MCP names, or other raw payload fields.
- Use these exact fixed labels:
  `Responding…`, `Planning work…`, `Analyzing the task…`, `Reading files…`,
  `Listing files…`, `Searching codebase…`, `Inspecting codebase…`,
  `Running command…`, `Editing file…`, `Using tool…`,
  `Starting subagent…`, `Updating subagent…`, `Resuming subagent…`,
  `Waiting for subagents…`, `Closing subagent…`,
  `Subagent started working…`, `Coordinating with subagent…`,
  `Subagent interrupted…`, `Searching web…`, `Reading web page…`,
  `Searching within web page…`, `Browsing web…`, `Inspecting image…`,
  `Waiting…`, `Generating image…`, `Starting review…`, `Finishing review…`,
  and `Summarizing conversation context…`.
- `Working…` is the fixed fallback for an unknown active item. `Thinking…` is
  the fallback for an active turn with no displayable activity.
- File changes never count or name files. MCP and dynamic tools always display
  only `Using tool…`. Plans never expose step text.
- User messages and hook prompts produce no activity note.
- Preserve the current 250 ms presentation throttle and response-retention
  behavior.
- Voice lifecycle states remain silent; recognized speech still takes priority
  over the shared activity note.
- Implement each task test-first and commit it only after its focused tests
  pass.

---

### Task 1: Expose Reasoning Summary Deltas

**Files:**
- Modify: `DesktopPet/Protocol/CodexModels.swift:150-176,203-215`
- Modify: `DesktopPetTests/CodexEventMapperTests.swift:4-31,180-224`

**Interfaces:**
- Consumes: app-server notification `item/reasoning/summaryTextDelta`.
- Produces:

```swift
case reasoningSummaryDelta(
    threadId: String,
    turnId: String,
    itemId: String,
    delta: String
)
```

- [ ] **Step 1: Write the failing mapper test**

Add this focused test to `CodexEventMapperTests`:

```swift
func testMapsReasoningSummaryDelta() throws {
    XCTAssertEqual(
        try CodexEventMapper.map(
            method: "item/reasoning/summaryTextDelta",
            params: .object([
                "threadId": .string("thread-1"),
                "turnId": .string("turn-1"),
                "itemId": .string("reasoning-1"),
                "summaryIndex": .number(0),
                "delta": .string("Checking the event flow"),
            ])
        ),
        .event(.reasoningSummaryDelta(
            threadId: "thread-1",
            turnId: "turn-1",
            itemId: "reasoning-1",
            delta: "Checking the event flow"
        ))
    )
}
```

Add this malformed case to `testMalformedKnownNotificationsThrow()`:

```swift
(
    "item/reasoning/summaryTextDelta",
    .object([
        "threadId": .string("thread"),
        "turnId": .string("turn"),
        "itemId": .string("reasoning"),
        "summaryIndex": .number(0),
    ])
),
```

- [ ] **Step 2: Run the mapper test and verify it fails**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/desktop-pet-activity-notes-derived-data \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexEventMapperTests
```

Expected: compilation fails because `CodexEvent.reasoningSummaryDelta` does not
exist.

- [ ] **Step 3: Add the event and strict mapper case**

Add the produced case to `CodexEvent`. Add this branch beside the existing
agent-message delta branch:

```swift
case "item/reasoning/summaryTextDelta":
    let threadID = try requireString("threadId", in: params, method: method)
    let turnID = try requireString("turnId", in: params, method: method)
    let itemID = try requireString("itemId", in: params, method: method)
    guard params["summaryIndex"]?.int64Value != nil else {
        throw invalid(method, "summaryIndex must be an exact 64-bit integer")
    }
    guard let delta = params["delta"]?.stringValue else {
        throw invalid(method, "delta must be a string")
    }
    return .event(.reasoningSummaryDelta(
        threadId: threadID,
        turnId: turnID,
        itemId: itemID,
        delta: delta
    ))
```

Do not map `item/reasoning/textDelta`; that is raw reasoning rather than the
user-facing summary.

- [ ] **Step 4: Run the focused mapper tests**

Run the command from Step 2.

Expected: `CodexEventMapperTests` passes.

- [ ] **Step 5: Commit the protocol chunk**

```bash
git add DesktopPet/Protocol/CodexModels.swift DesktopPetTests/CodexEventMapperTests.swift
git commit -m "feat: expose Codex reasoning summaries"
```

---

### Task 2: Build the Bounded Activity Projection

**Files:**
- Create: `DesktopPet/Session/CodexActivityProjection.swift`
- Create: `DesktopPetTests/CodexActivityProjectionTests.swift`

The synchronized Xcode groups already include new files automatically; do not
edit `DesktopPet.xcodeproj/project.pbxproj`.

**Interfaces:**
- Consumes: raw `item/started` and `item/completed` `JSONValue` objects, agent
  message deltas, and reasoning-summary deltas.
- Produces:

```swift
struct CodexActivityProjection {
    static let textByteLimit = 512

    private(set) var revision: UInt64 = 0
    var text: String { get }
    var activeItemCount: Int { get }

    mutating func start(_ item: JSONValue)
    mutating func complete(_ item: JSONValue)

    @discardableResult
    mutating func appendAgentMessageDelta(
        itemID: String,
        delta: String
    ) -> Bool

    mutating func appendReasoningSummaryDelta(
        itemID: String,
        delta: String
    )

    mutating func reset()
}
```

`appendAgentMessageDelta` returns `true` only for a tracked commentary-phase
item. `PetSession` uses that result to keep commentary out of `responseText`
while preserving phase-unknown response compatibility.

- [ ] **Step 1: Write failing fixed-mapping tests**

Create `CodexActivityProjectionTests.swift` with the helper and table below:

```swift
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

    private func item(
        _ type: String,
        _ fields: [String: JSONValue] = [:]
    ) -> JSONValue {
        var object = fields
        object["id"] = .string("item-\(type)-\(fields.count)")
        object["type"] = .string(type)
        return .object(object)
    }
}
```

- [ ] **Step 2: Add failing selection, narrative, and privacy tests**

Add these tests to the same class:

```swift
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
```

The helper deliberately derives IDs from field counts. When a test supplies an
explicit `id`, update the helper so caller fields win:

```swift
if object["id"] == nil {
    object["id"] = .string("item-\(type)-\(fields.count)")
}
object["type"] = .string(type)
```

- [ ] **Step 3: Run the projection tests and verify they fail**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/desktop-pet-activity-notes-derived-data \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexActivityProjectionTests
```

Expected: compilation fails because `CodexActivityProjection` does not exist.

- [ ] **Step 4: Implement the minimal projection**

Create `CodexActivityProjection.swift`. Use these internal shapes:

```swift
import Foundation

struct CodexActivityProjection {
    static let textByteLimit = 512

    private enum Kind: Equatable {
        case fixed
        case commentary
        case reasoning

        var isNarrative: Bool {
            self == .commentary || self == .reasoning
        }
    }

    private struct Entry {
        let id: String
        let kind: Kind
        let countsAsTool: Bool
        var text: String
        var narrative: BoundedActivityText?
        var isVisible: Bool
    }

    private struct Snapshot: Equatable {
        let text: String
        let activeItemCount: Int
    }

    private var entries: [String: Entry] = [:]
    private var order: [String] = []
    private var retainedNarrative = ""

    private(set) var revision: UInt64 = 0

    var text: String {
        currentEntry?.text ?? retainedNarrative
    }

    var activeItemCount: Int {
        entries.values.lazy.filter(\.countsAsTool).count
    }

    private var currentEntry: Entry? {
        order.reversed().compactMap { entries[$0] }.first(where: \.isVisible)
    }

    private var snapshot: Snapshot {
        Snapshot(text: text, activeItemCount: activeItemCount)
    }
}
```

Use a streaming normalizer so chunk boundaries do not add or remove word
spacing, and so no unbounded source buffer is retained:

```swift
private struct BoundedActivityText {
    private(set) var value = ""
    private var byteCount = 0
    private var pendingSpace = false
    private(set) var isTruncated = false

    var displayText: String {
        guard !value.isEmpty else { return "" }
        return isTruncated ? value + "…" : value
    }

    mutating func append(_ fragment: String) {
        guard !isTruncated else { return }

        for character in fragment {
            if character.isWhitespace {
                pendingSpace = !value.isEmpty
                continue
            }

            let addition = (pendingSpace ? " " : "") + String(character)
            let additionBytes = addition.utf8.count
            if byteCount + additionBytes > CodexActivityProjection.textByteLimit {
                truncateForMarker()
                return
            }

            value.append(addition)
            byteCount += additionBytes
            pendingSpace = false
        }
    }

    private mutating func truncateForMarker() {
        let contentLimit =
            CodexActivityProjection.textByteLimit - "…".utf8.count
        while byteCount > contentLimit, !value.isEmpty {
            let removed = value.removeLast()
            byteCount -= String(removed).utf8.count
        }
        isTruncated = true
        pendingSpace = false
    }
}
```

If the next character would exceed 512 bytes while the current value is already
larger than the 509-byte marker budget, `truncateForMarker()` removes complete
Swift `Character` values before appending the marker. It never splits UTF-8.

Implement lifecycle mutation with snapshot-based revision updates:

```swift
mutating func start(_ item: JSONValue) {
    guard let entry = Self.entry(from: item) else { return }
    let previous = snapshot

    retainedNarrative = ""
    for id in order where entries[id]?.kind.isNarrative == true {
        entries[id]?.isVisible = false
    }
    entries[entry.id] = entry
    order.removeAll { $0 == entry.id }
    order.append(entry.id)
    advanceRevision(from: previous)
}

mutating func complete(_ item: JSONValue) {
    guard
        let id = item["id"]?.stringValue,
        let entry = entries[id]
    else { return }
    let previous = snapshot
    let wasCurrent = currentEntry?.id == id

    entries.removeValue(forKey: id)
    order.removeAll { $0 == id }
    if wasCurrent, entry.kind.isNarrative, !entry.text.isEmpty {
        retainedNarrative = entry.text
    }
    advanceRevision(from: previous)
}

@discardableResult
mutating func appendAgentMessageDelta(
    itemID: String,
    delta: String
) -> Bool {
    guard entries[itemID]?.kind == .commentary else { return false }
    updateNarrative(itemID: itemID, delta: delta)
    return true
}

mutating func appendReasoningSummaryDelta(
    itemID: String,
    delta: String
) {
    guard entries[itemID]?.kind == .reasoning else { return }
    updateNarrative(itemID: itemID, delta: delta)
}

mutating func reset() {
    let previous = snapshot
    entries.removeAll()
    order.removeAll()
    retainedNarrative = ""
    advanceRevision(from: previous)
}

private mutating func updateNarrative(
    itemID: String,
    delta: String
) {
    let previous = snapshot
    guard var entry = entries[itemID] else { return }
    var narrative = entry.narrative ?? BoundedActivityText()
    narrative.append(delta)
    entry.narrative = narrative
    entry.text = narrative.displayText
    entry.isVisible = !entry.text.isEmpty
    entries[itemID] = entry
    if entry.isVisible {
        retainedNarrative = ""
        order.removeAll { $0 == itemID }
        order.append(itemID)
    }
    advanceRevision(from: previous)
}

private mutating func advanceRevision(from previous: Snapshot) {
    if snapshot != previous {
        revision &+= 1
    }
}
```

Implement `entry(from:)` without reading unapproved fields:

```swift
private static func entry(from item: JSONValue) -> Entry? {
    guard
        let id = item["id"]?.stringValue,
        let type = item["type"]?.stringValue
    else { return nil }

    switch type {
    case "userMessage", "hookPrompt":
        return nil
    case "agentMessage":
        guard item["phase"]?.stringValue == "commentary" else {
            return fixed(
                id: id,
                text: "Responding…",
                countsAsTool: false
            )
        }
        var narrative = BoundedActivityText()
        narrative.append(item["text"]?.stringValue ?? "")
        return Entry(
            id: id,
            kind: .commentary,
            countsAsTool: false,
            text: narrative.displayText,
            narrative: narrative,
            isVisible: !narrative.displayText.isEmpty
        )
    case "plan":
        return fixed(id: id, text: "Planning work…")
    case "reasoning":
        return Entry(
            id: id,
            kind: .reasoning,
            countsAsTool: true,
            text: "Analyzing the task…",
            narrative: BoundedActivityText(),
            isVisible: true
        )
    case "commandExecution":
        return fixed(id: id, text: commandText(from: item))
    case "fileChange":
        return fixed(id: id, text: "Editing file…")
    case "mcpToolCall", "dynamicToolCall":
        return fixed(id: id, text: "Using tool…")
    case "collabAgentToolCall":
        let text: String
        switch item["tool"]?.stringValue {
        case "spawnAgent": text = "Starting subagent…"
        case "sendInput": text = "Updating subagent…"
        case "resumeAgent": text = "Resuming subagent…"
        case "wait": text = "Waiting for subagents…"
        case "closeAgent": text = "Closing subagent…"
        default: text = "Working…"
        }
        return fixed(id: id, text: text)
    case "subAgentActivity":
        let text: String
        switch item["kind"]?.stringValue {
        case "started": text = "Subagent started working…"
        case "interacted": text = "Coordinating with subagent…"
        case "interrupted": text = "Subagent interrupted…"
        default: text = "Working…"
        }
        return fixed(id: id, text: text)
    case "webSearch":
        let text: String
        switch item["action"]?["type"]?.stringValue {
        case "search": text = "Searching web…"
        case "openPage": text = "Reading web page…"
        case "findInPage": text = "Searching within web page…"
        default: text = "Browsing web…"
        }
        return fixed(id: id, text: text)
    case "imageView":
        return fixed(id: id, text: "Inspecting image…")
    case "sleep":
        return fixed(id: id, text: "Waiting…")
    case "imageGeneration":
        return fixed(id: id, text: "Generating image…")
    case "enteredReviewMode":
        return fixed(id: id, text: "Starting review…")
    case "exitedReviewMode":
        return fixed(id: id, text: "Finishing review…")
    case "contextCompaction":
        return fixed(id: id, text: "Summarizing conversation context…")
    default:
        return fixed(id: id, text: "Working…")
    }
}

private static func fixed(
    id: String,
    text: String,
    countsAsTool: Bool = true
) -> Entry {
    Entry(
        id: id,
        kind: .fixed,
        countsAsTool: countsAsTool,
        text: text,
        narrative: nil,
        isVisible: true
    )
}

private static func commandText(from item: JSONValue) -> String {
    let types = item["commandActions"]?.arrayValue?
        .compactMap { $0["type"]?.stringValue } ?? []
    let known = Set(["read", "listFiles", "search"])
    guard !types.isEmpty, types.allSatisfy({ known.contains($0) }) else {
        return "Running command…"
    }

    let uniqueTypes = Set(types)
    if uniqueTypes == Set(["read"]) {
        return "Reading files…"
    }
    if uniqueTypes == Set(["listFiles"]) {
        return "Listing files…"
    }
    if uniqueTypes == Set(["search"]) {
        return "Searching codebase…"
    }
    return "Inspecting codebase…"
}
```

- [ ] **Step 5: Run projection tests and correct only compile-level details**

Run the command from Step 3.

Expected: `CodexActivityProjectionTests` passes. Do not add payload heuristics,
event tombstones, completion timers, or extra mappings while correcting Swift
syntax.

- [ ] **Step 6: Commit the projection chunk**

```bash
git add DesktopPet/Session/CodexActivityProjection.swift DesktopPetTests/CodexActivityProjectionTests.swift
git commit -m "feat: project descriptive Codex activity"
```

---

### Task 3: Integrate Activity with PetSession

**Files:**
- Modify: `DesktopPet/Session/PetPresentationState.swift:37-56`
- Modify: `DesktopPet/Session/PetSession.swift:85-100,220-246,359-412,415-448,740-766,866-1003,1029-1114,1291-1318`
- Modify: `DesktopPetTests/PetSessionTests.swift:3200-3440`
- Modify: `DesktopPetTests/CharacterStateAdapterTests.swift:395-415`
- Modify: helper initializers in
  `DesktopPetTests/ConversationProjectionTests.swift:475-493` and
  `DesktopPetTests/ConversationSurfaceModelTests.swift:956-976`

**Interfaces:**
- Consumes: `CodexActivityProjection` and
  `CodexEvent.reasoningSummaryDelta`.
- Produces:

```swift
var activityText: String { activityProjection.text }
```

and the safe numeric presentation field:

```swift
let activityRevision: UInt64
```

`PetPresentationState` continues to contain no narrative text.

- [ ] **Step 1: Write failing session routing tests**

Add these tests to `PetSessionTests` near the existing presentation-state
tests:

```swift
func testSessionProjectsItemActivityAndResetsAtTurnCompletion() async {
    let service = FakeCodexService()
    let session = makeConnectedSession(service: service)
    await session.connect()
    session.composerText = "Start"
    await session.send()

    let command: JSONValue = .object([
        "id": .string("command"),
        "type": .string("commandExecution"),
        "command": .string("cat /private/file"),
        "commandActions": .array([
            .object([
                "type": .string("read"),
                "path": .string("/private/file"),
            ]),
        ]),
    ])
    session.receive(.itemStarted(
        threadId: "live-thread",
        turnId: "turn-1",
        item: command
    ))

    XCTAssertEqual(session.activityText, "Reading files…")
    XCTAssertEqual(session.presentationState.activeToolCount, 1)
    XCTAssertGreaterThan(session.presentationState.activityRevision, 0)
    XCTAssertFalse(session.activityText.contains("/private/file"))

    session.receive(.turnCompleted(
        threadId: "live-thread",
        turnId: "turn-1",
        status: .completed,
        message: nil
    ))
    XCTAssertEqual(session.activityText, "")
    XCTAssertEqual(session.presentationState.activeToolCount, 0)
}

func testCommentaryRoutesToActivityWhileFinalMessageRoutesToResponse() async {
    let service = FakeCodexService()
    let session = makeConnectedSession(service: service)
    await session.connect()
    session.composerText = "Start"
    await session.send()

    let commentary: JSONValue = .object([
        "id": .string("commentary"),
        "type": .string("agentMessage"),
        "phase": .string("commentary"),
        "text": .string(""),
    ])
    session.receive(.itemStarted(
        threadId: "live-thread",
        turnId: "turn-1",
        item: commentary
    ))
    session.receive(.agentDelta(
        threadId: "live-thread",
        turnId: "turn-1",
        itemId: "commentary",
        delta: "Inspecting the session"
    ))
    XCTAssertEqual(session.activityText, "Inspecting the session")
    XCTAssertEqual(session.responseText, "")

    let final: JSONValue = .object([
        "id": .string("final"),
        "type": .string("agentMessage"),
        "phase": .string("final_answer"),
        "text": .string(""),
    ])
    session.receive(.itemStarted(
        threadId: "live-thread",
        turnId: "turn-1",
        item: final
    ))
    session.receive(.agentDelta(
        threadId: "live-thread",
        turnId: "turn-1",
        itemId: "final",
        delta: "Done."
    ))
    XCTAssertEqual(session.responseText, "Done.")
}

func testSessionConsumesOnlyReasoningSummaryText() async {
    let service = FakeCodexService()
    let session = makeConnectedSession(service: service)
    await session.connect()
    session.composerText = "Start"
    await session.send()
    session.receive(.itemStarted(
        threadId: "live-thread",
        turnId: "turn-1",
        item: .object([
            "id": .string("reasoning"),
            "type": .string("reasoning"),
            "content": .array([.string("private raw reasoning")]),
        ])
    ))
    session.receive(.reasoningSummaryDelta(
        threadId: "live-thread",
        turnId: "turn-1",
        itemId: "reasoning",
        delta: "Comparing implementations"
    ))

    XCTAssertEqual(session.activityText, "Comparing implementations")
    XCTAssertFalse(session.activityText.contains("private raw reasoning"))
    XCTAssertFalse(
        String(reflecting: session.presentationState)
            .contains("Comparing implementations")
    )
}
```

- [ ] **Step 2: Run the session tests and verify they fail**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/desktop-pet-activity-notes-derived-data \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/PetSessionTests
```

Expected: compilation fails because `activityText`, `activityRevision`, and the
new event handling do not exist.

- [ ] **Step 3: Replace the tool-ID set with the activity projection**

In `PetSession`, replace:

```swift
private var activeToolItemIDs: Set<String> = []
```

with:

```swift
private var activityProjection = CodexActivityProjection()

var activityText: String {
    activityProjection.text
}
```

Replace every `activeToolItemIDs.removeAll()` lifecycle reset with:

```swift
activityProjection.reset()
```

The current reset sites are connect replacement, reconnect, shutdown, send,
selection commit, turn start, non-active thread status, disconnect, and
`finishTurn`.

Delete `activeToolItemID(from:)`. In `publishPresentationState()`, use:

```swift
activityRevision: activityProjection.revision,
activeToolCount: activityProjection.activeItemCount,
```

- [ ] **Step 4: Route item and narrative events**

Replace the relevant receive branches with:

```swift
case let .agentDelta(threadID, turnID, itemID, delta):
    guard
        threadID == threadInfo?.id,
        turnID == activeTurnID
    else { return }
    if activityProjection.appendAgentMessageDelta(
        itemID: itemID,
        delta: delta
    ) {
        return
    }
    guard turnID == petOwnedTurnID else { return }
    appendResponse(delta)

case let .reasoningSummaryDelta(threadID, turnID, itemID, delta):
    guard
        threadID == threadInfo?.id,
        turnID == activeTurnID
    else { return }
    activityProjection.appendReasoningSummaryDelta(
        itemID: itemID,
        delta: delta
    )

case let .itemStarted(threadID, turnID, item):
    guard
        threadID == threadInfo?.id,
        turnID == activeTurnID
    else { return }
    activityProjection.start(item)
    guard turnID == petOwnedTurnID else { return }
    cacheFileChange(item)

case let .itemCompleted(threadID, turnID, item):
    guard
        threadID == threadInfo?.id,
        turnID == activeTurnID
    else { return }
    activityProjection.complete(item)
    guard turnID == petOwnedTurnID else { return }
    cacheFileChange(item)
```

Add `.reasoningSummaryDelta` to `turnIdentity(for:)` and to the active cases in
`provisionalActiveTurnID()`. Treat it like `.agentDelta` in
`bufferableThreadID(for:)`: it is not independently buffered during selection.
Update all exhaustive event switches without changing their existing policy.

- [ ] **Step 5: Add the safe revision field and update fixtures**

Add `activityRevision` immediately after `responseRevision` in
`PetPresentationState`, including `.offline`. Update the three test helper
constructors to pass `0` by default:

```swift
activityRevision: 0,
```

Do not put `activityText` or any activity payload in `PetPresentationState`.

- [ ] **Step 6: Run focused session and adapter tests**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/desktop-pet-activity-notes-derived-data \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/PetSessionTests \
  -only-testing:DesktopPetTests/CharacterStateAdapterTests \
  -only-testing:DesktopPetTests/ConversationProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests
```

Expected: all selected suites pass. The existing presentation privacy
assertions must remain unchanged and pass.

- [ ] **Step 7: Commit the session integration**

```bash
git add DesktopPet/Session/PetPresentationState.swift DesktopPet/Session/PetSession.swift DesktopPetTests/PetSessionTests.swift DesktopPetTests/CharacterStateAdapterTests.swift DesktopPetTests/ConversationProjectionTests.swift DesktopPetTests/ConversationSurfaceModelTests.swift
git commit -m "feat: route Codex activity through session"
```

---

### Task 4: Present Activity in the Existing Text and Voice Surface

**Files:**
- Modify: `DesktopPet/Conversation/ConversationProjection.swift:12-84,134-168`
- Modify: `DesktopPet/Conversation/ConversationSurfaceModel.swift:16-110`
- Modify: `DesktopPet/Conversation/ConversationPanelController.swift:119-137,286-306`
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift:317-341`
- Modify: `DesktopPetTests/ConversationProjectionTests.swift:245-275,475-493`
- Modify: `DesktopPetTests/ConversationSurfaceModelTests.swift:220-260,510-705,956-976`

**Interfaces:**
- Consumes: `PetPresentationState.activityRevision` and
  `PetSession.activityText`.
- Produces the revised consume signatures:

```swift
mutating func consume(
    _ state: PetPresentationState,
    responseText: () -> String,
    activityText: () -> String = { "" },
    now: Date
)

func consume(
    _ presentation: PetPresentationState,
    responseText: () -> String,
    activityText: () -> String = { "" }
)
```

and the single waiting-label source:

```swift
var waitingStatusText: String {
    liveStatus?.text ?? "Thinking…"
}
```

- [ ] **Step 1: Write failing conversation projection tests**

Add focused tests to `ConversationProjectionTests`:

```swift
func testWorkingStatusPrefersDescriptiveActivityThenFallsBack() {
    var projection = ConversationHistoryProjection()
    let now = Date(timeIntervalSinceReferenceDate: 15_000)

    projection.consume(
        state(
            taskID: "task",
            turnID: "turn",
            revision: 0,
            activityRevision: 1,
            activeToolCount: 1
        ),
        responseText: { "" },
        activityText: { "Reading files…" },
        now: now
    )
    XCTAssertEqual(projection.liveStatus?.text, "Reading files…")

    projection.consume(
        state(
            taskID: "task",
            turnID: "turn",
            revision: 0,
            activityRevision: 2,
            activeToolCount: 1
        ),
        responseText: { "" },
        activityText: { "" },
        now: now
    )
    XCTAssertEqual(projection.liveStatus?.text, "Working…")

    projection.consume(
        state(
            taskID: "task",
            turnID: "turn",
            revision: 0,
            activityRevision: 3,
            activeToolCount: 0
        ),
        responseText: { "" },
        activityText: { "" },
        now: now
    )
    XCTAssertEqual(projection.liveStatus?.text, "Thinking…")
}

func testResponseContentDisplacesActivityStatus() {
    var projection = ConversationHistoryProjection()
    let now = Date(timeIntervalSinceReferenceDate: 15_100)

    projection.consume(
        state(
            taskID: "task",
            turnID: "turn",
            revision: 0,
            activityRevision: 1,
            activeToolCount: 1
        ),
        responseText: { "" },
        activityText: { "Editing file…" },
        now: now
    )
    projection.consume(
        state(
            taskID: "task",
            turnID: "turn",
            revision: 1,
            activityRevision: 1,
            activeToolCount: 1
        ),
        responseText: { "New response" },
        activityText: {
            XCTFail("Unchanged activity revision must not reread activity")
            return ""
        },
        now: now
    )

    XCTAssertEqual(
        projection.visibleMessages(at: now).map(\.text),
        ["New response"]
    )
    XCTAssertNil(projection.liveStatus)
}
```

Extend the local `state` helper with:

```swift
activityRevision: UInt64 = 0,
activeToolCount: Int = 0
```

and pass both fields into `PetPresentationState`.

- [ ] **Step 2: Write failing text/voice surface-model tests**

Add these tests to `ConversationSurfaceModelTests`:

```swift
func testWaitingAndVoiceUseTheSameDescriptiveActivity() {
    let model = ConversationSurfaceModel()
    model.activate()
    model.beginWaiting()
    model.consume(
        presentation(
            health: .working,
            turnID: "turn",
            responseRevision: 0,
            activityRevision: 1,
            activeToolCount: 1
        ),
        responseText: { "" },
        activityText: { "Searching codebase…" }
    )

    XCTAssertEqual(model.waitingStatusText, "Searching codebase…")

    model.consumeVoice(
        LiveVoicePresentation(
            state: .listening(muted: false),
            userCaption: nil,
            assistantCaption: nil
        )
    )
    XCTAssertEqual(model.voiceComposerDisplayText, "Searching codebase…")
    XCTAssertNil(model.displayedLiveStatus)
}

func testVoiceTranscriptStillPrecedesDescriptiveActivity() {
    let model = ConversationSurfaceModel()
    model.activate()
    model.consumeVoice(
        LiveVoicePresentation(
            state: .listening(muted: false),
            userCaption: LiveVoiceCaption(
                role: .user,
                text: "Recognized speech",
                isFinal: false,
                wasTruncated: false,
                revision: 1
            ),
            assistantCaption: nil
        )
    )
    model.consume(
        presentation(
            health: .working,
            turnID: "turn",
            responseRevision: 0,
            activityRevision: 1,
            activeToolCount: 1
        ),
        responseText: { "" },
        activityText: { "Using tool…" }
    )

    XCTAssertEqual(model.voiceComposerDisplayText, "Recognized speech")
}
```

Extend the local `presentation` helper with defaulted `activityRevision` and
`activeToolCount` parameters.

- [ ] **Step 3: Run conversation tests and verify they fail**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/desktop-pet-activity-notes-derived-data \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests
```

Expected: compilation fails because the consume signatures and
`waitingStatusText` have not been updated.

- [ ] **Step 4: Cache activity by revision in the conversation projection**

Add:

```swift
private var activityRevision: UInt64?
private var activityText = ""
```

On task replacement, set `activityRevision = nil` and clear
`cachedActivityText`.
Inside `consume`, before response materialization, add:

```swift
if activityRevision != state.activityRevision {
    activityRevision = state.activityRevision
    activityText = activityText()
}
```

Avoid the property/closure name collision by naming the stored property
`cachedActivityText` in production:

```swift
private var cachedActivityText = ""
```

Then update the working branch:

```swift
case .working where responseMessageID == nil:
    if !cachedActivityText.isEmpty {
        text = cachedActivityText
    } else {
        text = state.activeToolCount > 0 ? "Working…" : "Thinking…"
    }
```

Keep attention and error cases ahead of working status, and keep the
`responseMessageID == nil` guard so response content wins immediately.

- [ ] **Step 5: Thread the activity closure through model and controller**

Update `ConversationSurfaceModel.consume` with the defaulted closure shown in
the interface block, and forward it to `ConversationHistoryProjection`.
Keep the default so unchanged tests and callers represent “no descriptive
activity” without mechanical edits. The focused tests pass explicit closures.

In `ConversationPanelController`, both the initial consume and the two
presentation subscribers must pass:

```swift
activityText: { [weak session] in
    session?.activityText ?? ""
}
```

Use `[weak self]` in the throttled subscriber where the response closure already
uses `self`.

Add:

```swift
var waitingStatusText: String {
    liveStatus?.text ?? "Thinking…"
}
```

The existing `voiceComposerDisplayText` already gives a nonempty transcript
priority over `liveStatus`, so do not add voice-specific branching.

- [ ] **Step 6: Remove the hard-coded waiting label**

In `ConversationSurfaceView.waiting`, replace:

```swift
Text("Thinking…")
```

with:

```swift
Text(verbatim: model.waitingStatusText)
```

Do not add another bubble, status block, role label, or voice placeholder.

- [ ] **Step 7: Run focused feature suites**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath /tmp/desktop-pet-activity-notes-derived-data \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexEventMapperTests \
  -only-testing:DesktopPetTests/CodexActivityProjectionTests \
  -only-testing:DesktopPetTests/PetSessionTests \
  -only-testing:DesktopPetTests/CharacterStateAdapterTests \
  -only-testing:DesktopPetTests/ConversationProjectionTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests \
  -only-testing:DesktopPetTests/ConversationPanelTests
```

Expected: all selected suites pass.

- [ ] **Step 8: Commit the presentation chunk**

```bash
git add DesktopPet/Conversation/ConversationProjection.swift DesktopPet/Conversation/ConversationSurfaceModel.swift DesktopPet/Conversation/ConversationPanelController.swift DesktopPet/Conversation/ConversationSurfaceView.swift DesktopPetTests/ConversationProjectionTests.swift DesktopPetTests/ConversationSurfaceModelTests.swift
git commit -m "feat: show descriptive Codex activity"
```

---

### Task 5: Final Verification

**Files:**
- Verify only; modify a file only if a failing test identifies a regression
  caused by Tasks 1-4.

**Interfaces:**
- Consumes: all four committed implementation chunks.
- Produces: verified feature branch with no uncommitted changes.

- [ ] **Step 1: Run whitespace and forbidden-surface checks**

Run:

```bash
git diff --check codex/mirror-conversation-layout...HEAD
rg -n 'Listening…|Stopping…|Using <|Editing [0-9]|Planning the work|Planning work\\.\\.\\.|Editing file\\.\\.\\.|Using tool\\.\\.\\.' DesktopPet DesktopPetTests
```

Expected:

- `git diff --check` has no output.
- No voice lifecycle status is reintroduced.
- No app-name or file-count formatting exists.
- UI strings use the project-standard single-character ellipsis rather than
  three ASCII periods.

- [ ] **Step 2: Run the complete repository check**

Run:

```bash
./scripts/check
```

Expected: Node voice tests, the full macOS test suite, the Release build, and
the Character checks all pass.

- [ ] **Step 3: Inspect final scope**

Run:

```bash
git status --short
git diff --stat codex/mirror-conversation-layout...HEAD
git log --oneline --decorate codex/mirror-conversation-layout..HEAD
```

Expected:

- worktree is clean;
- only the design, plan, protocol event, activity projection, session
  integration, existing conversation presentation, and their tests differ;
- implementation history contains one focused commit for each task.
