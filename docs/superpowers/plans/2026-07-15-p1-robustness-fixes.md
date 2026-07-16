# P1 Robustness Fixes Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Make approvals fully informed, preserve JSON-RPC traffic without loss or reordering, and bound RPC and subprocess lifecycles with deterministic recovery.

**Architecture:** Keep the existing SwiftUI/MainActor → `CodexAppServer` actor → `ProcessRPCTransport` actor layers. Add only small typed approval helpers and one dependency-free subprocess utility; retain JSONL framing and existing wire formats.

**Tech Stack:** Swift 6, SwiftUI, Foundation `Process`/`Pipe`, XCTest, Xcode 26, macOS 14+

## Global Constraints

- Work directly on `master`.
- Preserve the existing SwiftUI, actor, and JSON-RPC architecture.
- Add no third-party dependencies.
- Make no unrelated refactors or P2 fixes.
- Default JSON-RPC request deadline: 30 seconds.
- Login-shell deadline: 10 seconds.
- Graceful subprocess termination period: one second before `SIGKILL`.
- Treat malformed JSON-RPC input and request timeouts as fatal connection corruption.

---

### Task 1: Informed approval presentation

**Files:**
- Modify: `DesktopPet/Protocol/ServerRequestAnswer.swift`
- Modify: `DesktopPet/Session/PetSession.swift`
- Modify: `DesktopPet/UI/PendingRequestCard.swift`
- Modify: `DesktopPetTests/PetSessionTests.swift`
- Modify: `DesktopPetTests/ServerRequestAnswerTests.swift`

**Interfaces:**
- Produces: `ApprovalDetail`, `PetSession.approvalDetails(for:)`, and `PendingServerRequest.availableApprovalDecisions`.
- Preserves: `ServerRequestAnswer.approval(_:)` and its existing JSON response format.

- [ ] **Step 1: Write failing approval-detail tests**

Add tests proving that a reason does not hide cached file changes and that every security-relevant command field is retained:

```swift
func testApprovalDetailsIncludeReasonAndCachedFileChanges() {
    let session = PetSession(
        serviceFactory: { FakeCodexService() },
        preferencesStore: InMemoryPetPreferencesStore(),
        cwd: "/tmp/project"
    )
    session.receive(
        .itemStarted(
            .object([
                "id": .string("change-1"),
                "type": .string("fileChange"),
                "changes": .array([
                    .object(["path": .string("Sources/App.swift")]),
                ]),
            ])
        )
    )
    let request = PendingServerRequest(
        id: .integer(1),
        method: "item/fileChange/requestApproval",
        params: .object([
            "itemId": .string("change-1"),
            "reason": .string("Needs generated output"),
            "grantRoot": .string("/tmp/project/Generated"),
        ])
    )

    XCTAssertEqual(
        session.approvalDetails(for: request).map(\.label),
        ["Reason", "Requested changes", "Granted write root"]
    )
    XCTAssertTrue(
        session.approvalDetails(for: request)[1].value.contains("Sources/App.swift")
    )
}

func testApprovalDetailsIncludeCommandNetworkAndPolicyContext() {
    let session = PetSession(
        serviceFactory: { FakeCodexService() },
        preferencesStore: InMemoryPetPreferencesStore(),
        cwd: "/tmp/project"
    )
    let request = PendingServerRequest(
        id: .integer(2),
        method: "item/commandExecution/requestApproval",
        params: .object([
            "command": .string("curl https://example.com"),
            "cwd": .string("/tmp/project"),
            "networkApprovalContext": .object([
                "host": .string("example.com"),
                "protocol": .string("https"),
            ]),
            "additionalPermissions": .object([
                "network": .object(["enabled": .bool(true)]),
            ]),
            "proposedExecpolicyAmendment": .array([.string("curl")]),
            "proposedNetworkPolicyAmendments": .array([
                .object(["action": .string("allow"), "host": .string("example.com")]),
            ]),
        ])
    )

    XCTAssertEqual(
        session.approvalDetails(for: request).map(\.label),
        [
            "Command", "Working directory", "Network access",
            "Additional permissions", "Execution policy amendment",
            "Network policy amendments",
        ]
    )
}
```

- [ ] **Step 2: Write failing decision-filter tests**

```swift
func testApprovalDecisionsHonorAvailableStringDecisionsInProtocolOrder() {
    let request = PendingServerRequest(
        id: .integer(3),
        method: "item/commandExecution/requestApproval",
        params: .object([
            "availableDecisions": .array([
                .string("decline"),
                .object(["acceptWithExecpolicyAmendment": .object([:])]),
                .string("cancel"),
            ]),
        ])
    )

    XCTAssertEqual(request.availableApprovalDecisions, [.decline, .cancel])
}

func testApprovalDecisionsUseCompatibleDefaultsWhenRestrictionIsAbsent() {
    let request = PendingServerRequest(
        id: .integer(4),
        method: "item/fileChange/requestApproval",
        params: .object([:])
    )

    XCTAssertEqual(
        request.availableApprovalDecisions,
        [.accept, .acceptForSession, .decline, .cancel]
    )
}
```

- [ ] **Step 3: Run the focused tests and verify RED**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' -derivedDataPath build -only-testing:DesktopPetTests/PetSessionTests -only-testing:DesktopPetTests/ServerRequestAnswerTests
```

Expected: compilation fails because `approvalDetails(for:)` and `availableApprovalDecisions` do not exist.

- [ ] **Step 4: Add the minimal typed presentation model**

In `PetSession.swift`, replace `context(for:)` with:

```swift
struct ApprovalDetail: Identifiable, Equatable, Sendable {
    let label: String
    let value: String
    var id: String { label }
}

func approvalDetails(for request: PendingServerRequest) -> [ApprovalDetail] {
    var details: [ApprovalDetail] = []

    func append(_ label: String, _ value: JSONValue?) {
        guard let value, value != .null else { return }
        details.append(
            ApprovalDetail(
                label: label,
                value: value.stringValue ?? value.prettyPrinted
            )
        )
    }

    append("Command", request.params["command"])
    append("Working directory", request.params["cwd"])
    append("Reason", request.params["reason"])
    append("Diff", request.params["diff"])
    if
        let itemID = request.params["itemId"]?.stringValue,
        let item = itemCache[itemID]
    {
        append("Requested changes", item)
    }
    append("Granted write root", request.params["grantRoot"])
    append("Network access", request.params["networkApprovalContext"])
    append("Additional permissions", request.params["additionalPermissions"])
    append("Execution policy amendment", request.params["proposedExecpolicyAmendment"])
    append("Network policy amendments", request.params["proposedNetworkPolicyAmendments"])
    return details
}
```

In `ServerRequestAnswer.swift`, make `ApprovalDecision` iterable/identifiable and add the filtered accessor:

```swift
enum ApprovalDecision: String, CaseIterable, Equatable, Identifiable, Sendable {
    case accept
    case acceptForSession
    case decline
    case cancel

    var id: String { rawValue }
}

extension PendingServerRequest {
    var availableApprovalDecisions: [ApprovalDecision] {
        guard let values = params["availableDecisions"]?.arrayValue else {
            return ApprovalDecision.allCases
        }
        return values.compactMap { value in
            value.stringValue.flatMap(ApprovalDecision.init(rawValue:))
        }
    }
}
```

- [ ] **Step 5: Render all details and only allowed decisions**

In `ApprovalRequestCard`, iterate `session.approvalDetails(for:)`, remove the separate working-directory block, and replace the fixed buttons with `ForEach(request.availableApprovalDecisions)` and an exhaustive `@ViewBuilder` switch. If no supported decision remains, show `This approval requires a decision this client cannot represent.` and send nothing.

```swift
ForEach(session.approvalDetails(for: request)) { detail in
    VStack(alignment: .leading, spacing: 3) {
        Text(detail.label).font(.caption2.weight(.semibold))
        Text(detail.value)
            .font(.caption.monospaced())
            .textSelection(.enabled)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(8)
    .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
}
```

Use this decision builder so labels, prominence, destructive role, and protocol order remain explicit:

```swift
@ViewBuilder
private var decisionButtons: some View {
    if request.availableApprovalDecisions.isEmpty {
        Text("This approval requires a decision this client cannot represent.")
            .font(.caption2)
            .foregroundStyle(.red)
    } else {
        ForEach(request.availableApprovalDecisions) { decision in
            decisionButton(decision)
        }
    }
}

@ViewBuilder
private func decisionButton(_ decision: ApprovalDecision) -> some View {
    switch decision {
    case .accept:
        Button("Allow once") { answer(.accept) }
            .buttonStyle(.borderedProminent)
    case .acceptForSession:
        Button("Allow session") { answer(.acceptForSession) }
    case .decline:
        Button("Decline") { answer(.decline) }
    case .cancel:
        Button("Cancel turn", role: .destructive) { answer(.cancel) }
    }
}
```

- [ ] **Step 6: Run focused and full tests and verify GREEN**

Run the focused command from Step 3, then:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' -derivedDataPath build
```

Expected: all tests pass.

- [ ] **Step 7: Commit Task 1**

```bash
git add DesktopPet/Protocol/ServerRequestAnswer.swift DesktopPet/Session/PetSession.swift DesktopPet/UI/PendingRequestCard.swift DesktopPetTests/PetSessionTests.swift DesktopPetTests/ServerRequestAnswerTests.swift
git commit -m "fix: show complete approval context"
```

---

### Task 2: Ordered, lossless JSON-RPC delivery

**Files:**
- Modify: `DesktopPet/Bridge/ProcessRPCTransport.swift`
- Modify: `DesktopPet/Bridge/CodexAppServer.swift`
- Modify: `DesktopPetTests/ProcessTransportSupportTests.swift`
- Modify: `DesktopPetTests/CodexAppServerTests.swift`

**Interfaces:**
- Preserves: `RPCTransport.events` and `CodexAppServer.events` as `AsyncStream` APIs.
- Produces: one sequential reader task per process output pipe.

- [ ] **Step 1: Write a failing raw-transport burst test**

Create an executable temporary script that emits 750 numbered JSON lines, start `ProcessRPCTransport`, wait until the former 500-element buffer would be full, then consume the stream. Use an XCTest expectation with a two-second timeout so the old implementation fails instead of hanging.

```swift
func testProcessTransportPreservesLargeOrderedBurst() async throws {
    let script = try TemporaryExecutable(
        body: """
        #!/bin/sh
        i=0
        while [ "$i" -lt 750 ]; do
          printf '{"index":%s}\\n' "$i"
          i=$((i + 1))
        done
        while :; do :; done
        """
    )
    defer { script.remove() }
    let transport = ProcessRPCTransport(
        executableURL: script.url,
        workingDirectoryURL: script.url.deletingLastPathComponent(),
        environmentProvider: { ProcessInfo.processInfo.environment }
    )
    try await transport.start()
    try await Task.sleep(for: .milliseconds(150))

    let received = expectation(description: "all ordered lines")
    let reader = Task {
        var indexes: [Int] = []
        for await event in transport.events {
            guard case let .line(data) = event else { continue }
            let value = try? JSONDecoder().decode([String: Int].self, from: data)
            if let index = value?["index"] { indexes.append(index) }
            if indexes.count == 750 {
                received.fulfill()
                return indexes
            }
        }
        return indexes
    }

    await fulfillment(of: [received], timeout: 2)
    await transport.stop()
    reader.cancel()
    let indexes = await reader.value
    XCTAssertEqual(indexes, Array(0..<750))
}
```

Add this test-only helper:

```swift
private struct TemporaryExecutable {
    let url: URL

    init(body: String) throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("desktop-pet-test-\(UUID().uuidString)")
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: url.path
        )
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }
}
```

- [ ] **Step 2: Write a failing bridge-event burst test**

After a handshake, enqueue 750 agent-delta notifications without consuming `server.events`, then enqueue an unsupported request as a processing barrier. Wait for its method-not-supported response before starting the event iterator. Assert that all 750 deltas remain in order; the old `.bufferingNewest(500)` stream times out.

```swift
for index in 0..<750 {
    await transport.receive(
        try RPCWireEncoder.notification(
            method: "item/agentMessage/delta",
            params: .object(["delta": .string("\(index)")])
        )
    )
}
await transport.receive(
    try RPCWireEncoder.request(
        id: .string("barrier"),
        method: "future/barrier",
        params: .object([:])
    )
)
_ = await outgoing.next()
```

Consume `CodexEvent.agentDelta` values under a two-second XCTest expectation and compare them with `(0..<750).map(String.init)`.

- [ ] **Step 3: Run focused tests and verify RED**

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' -derivedDataPath build -only-testing:DesktopPetTests/ProcessTransportSupportTests -only-testing:DesktopPetTests/CodexAppServerTests
```

Expected: both burst expectations time out or receive only the newest 500 events.

- [ ] **Step 4: Make both streams lossless**

Replace each buffered construction with the default lossless `AsyncStream` initializer:

```swift
events = AsyncStream { continuation = $0 }
```

Do this in both `ProcessRPCTransport.init` and `CodexAppServer.init`. Continue ignoring no `yield` result because the stream now has no dropping state.

- [ ] **Step 5: Replace callback-spawned tasks with long-lived ordered readers**

Add `stdoutReaderTask` and `stderrReaderTask` properties. After `child.run()` succeeds, start exactly one detached blocking read loop per pipe:

```swift
stdoutReaderTask = Task.detached { [weak self] in
    while !Task.isCancelled {
        do {
            guard
                let data = try stdoutPipe.fileHandleForReading.read(upToCount: 64 * 1024),
                !data.isEmpty
            else { return }
            await self?.consumeStdout(data, generation: activeGeneration)
        } catch {
            return
        }
    }
}
```

Use the same pattern for stderr. Remove both `readabilityHandler` closures. On unexpected child exit, await both reader tasks before yielding `.terminated`, ensuring all final stdout lines precede the terminal event. On explicit stop, invalidate the generation, terminate the process, close handles, and cancel both readers; Task 3 will make that termination bounded and escalating.

- [ ] **Step 6: Run focused and full tests and verify GREEN**

Run the focused command from Step 3 and then the full test command from Task 1 Step 6.

Expected: all burst values are present in exact order and the full suite passes.

- [ ] **Step 7: Commit Task 2**

```bash
git add DesktopPet/Bridge/ProcessRPCTransport.swift DesktopPet/Bridge/CodexAppServer.swift DesktopPetTests/ProcessTransportSupportTests.swift DesktopPetTests/CodexAppServerTests.swift
git commit -m "fix: preserve ordered RPC traffic"
```

---

### Task 3: Bounded subprocess execution and deterministic shutdown

**Files:**
- Create: `DesktopPet/Bridge/Subprocess.swift`
- Create: `DesktopPetTests/SubprocessTests.swift`
- Modify: `DesktopPet/Bridge/ProcessRPCTransport.swift`
- Modify: `DesktopPetTests/ProcessTransportSupportTests.swift`

**Interfaces:**
- Produces: `Subprocess.run(...) async throws -> Subprocess.Output` and `Subprocess.terminate(_:gracePeriod:) async`.
- Changes: `LoginShellEnvironment.resolve(...)` and the injected `environmentProvider` become async.

- [ ] **Step 1: Write failing subprocess drain and timeout tests**

```swift
func testRunDrainsOutputWhileChildIsRunning() async throws {
    let output = try await Subprocess.run(
        executableURL: URL(fileURLWithPath: "/usr/bin/head"),
        arguments: ["-c", "131072", "/dev/zero"],
        timeout: .seconds(2),
        terminationGracePeriod: .milliseconds(50)
    )

    XCTAssertEqual(output.status, 0)
    XCTAssertEqual(output.stdout.count, 131_072)
}

func testRunTimesOutAndForceKillsTermIgnoringChild() async {
    do {
        _ = try await Subprocess.run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "trap '' TERM; while :; do :; done"],
            timeout: .milliseconds(50),
            terminationGracePeriod: .milliseconds(50)
        )
        XCTFail("Expected timeout")
    } catch let error as Subprocess.Error {
        XCTAssertEqual(error, .timedOut("/bin/sh"))
    } catch {
        XCTFail("Unexpected error: \(error)")
    }
}
```

- [ ] **Step 2: Run the subprocess tests and verify RED**

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' -derivedDataPath build -only-testing:DesktopPetTests/SubprocessTests
```

Expected: compilation fails because `Subprocess` does not exist.

- [ ] **Step 3: Implement the focused subprocess utility**

Create `Subprocess.swift` with:

```swift
import Darwin
import Foundation

enum Subprocess {
    struct Output: Equatable, Sendable {
        let status: Int32
        let stdout: Data
        let stderr: Data
    }

    enum Error: Swift.Error, Equatable, LocalizedError, Sendable {
        case timedOut(String)

        var errorDescription: String? {
            switch self {
            case let .timedOut(command): "\(command) timed out."
            }
        }
    }

    static func run(
        executableURL: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        workingDirectoryURL: URL? = nil,
        timeout: Duration,
        terminationGracePeriod: Duration = .seconds(1)
    ) async throws -> Output {
        let process = Process()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectoryURL
        if let environment { process.environment = environment }
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()
        let stdoutTask = Task.detached {
            try stdoutPipe.fileHandleForReading.readToEnd() ?? Data()
        }
        let stderrTask = Task.detached {
            try stderrPipe.fileHandleForReading.readToEnd() ?? Data()
        }

        let completed: Bool
        do {
            completed = try await waitForExit(process, timeout: timeout)
        } catch {
            await terminate(process, gracePeriod: terminationGracePeriod)
            _ = try? await stdoutTask.value
            _ = try? await stderrTask.value
            throw error
        }
        if !completed {
            await terminate(process, gracePeriod: terminationGracePeriod)
        }

        let stdout = try await stdoutTask.value
        let stderr = try await stderrTask.value
        guard completed else { throw Error.timedOut(executableURL.path) }
        return Output(
            status: process.terminationStatus,
            stdout: stdout,
            stderr: stderr
        )
    }

    static func terminate(
        _ process: Process,
        gracePeriod: Duration = .seconds(1)
    ) async {
        guard process.isRunning else { return }
        process.terminate()
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: gracePeriod)
        while process.isRunning, clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard process.isRunning else { return }
        _ = Darwin.kill(process.processIdentifier, SIGKILL)
        while process.isRunning {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func waitForExit(
        _ process: Process,
        timeout: Duration
    ) async throws -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while process.isRunning, clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        return !process.isRunning
    }
}
```

- [ ] **Step 4: Make environment resolution bounded and concurrently drained**

Change `LoginShellEnvironment.resolve` to `async throws` and replace its direct `Process`/`Pipe` implementation with:

```swift
let output = try await Subprocess.run(
    executableURL: shellURL,
    arguments: [
        "-lic",
        "/usr/bin/printf '__CODEX_ENV_START__\\0'; /usr/bin/env -0",
    ],
    environment: inherited,
    timeout: .seconds(10)
)
guard output.status == 0 else {
    throw ProcessTransportError.loginShellFailed(output.status)
}

var result = inherited
for (key, value) in parse(output.stdout) { result[key] = value }
return result
```

Change `ProcessRPCTransport.environmentProvider` to `@Sendable () async throws -> [String: String]`, await it in `start()`, and await the resolver inside the temporarily retained `CodexCLI.version` function.

- [ ] **Step 5: Use deterministic termination in the live transport**

In `ProcessRPCTransport.stop()`, invalidate the generation, close stdin to signal EOF, call `await Subprocess.terminate(child, gracePeriod: .seconds(1))`, await both reader tasks so the pipes drain, then clear handles and task references once. Ensure the stale termination handler cannot publish a user-visible disconnect after an explicit stop.

- [ ] **Step 6: Run focused and full tests and verify GREEN**

Run the command from Step 2, the process transport tests, and then the full test command.

Expected: output larger than a pipe buffer completes, the TERM-ignoring child is killed promptly, and all tests pass.

- [ ] **Step 7: Commit Task 3**

```bash
git add DesktopPet/Bridge/Subprocess.swift DesktopPet/Bridge/ProcessRPCTransport.swift DesktopPetTests/SubprocessTests.swift DesktopPetTests/ProcessTransportSupportTests.swift
git commit -m "fix: bound subprocess lifecycle"
```

---

### Task 4: RPC deadlines, cancellation cleanup, and fatal framing errors

**Files:**
- Modify: `DesktopPet/Bridge/CodexAppServer.swift`
- Modify: `DesktopPet/Bridge/ProcessRPCTransport.swift`
- Modify: `DesktopPetTests/CodexAppServerTests.swift`

**Interfaces:**
- Changes: `CodexAppServer.init(transport:requestTimeout:)`, default timeout 30 seconds.
- Adds: `CodexBridgeError.requestTimedOut(String)`.
- Removes: the redundant `CodexCLI.version` subprocess and `VersionProvider` injection.

- [ ] **Step 1: Write failing RPC timeout and cancellation tests**

```swift
func testRequestTimeoutFailsAndDisconnects() async throws {
    let transport = TestRPCTransport()
    var outgoing = transport.outgoing.makeAsyncIterator()
    let server = CodexAppServer(
        transport: transport,
        requestTimeout: .milliseconds(30)
    )
    var events = server.events.makeAsyncIterator()
    try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)
    _ = await events.next()

    let turn = Task { try await server.startTurn(threadId: "thread", text: "hello") }
    _ = await outgoing.next()

    do {
        _ = try await turn.value
        XCTFail("Expected timeout")
    } catch let error as CodexBridgeError {
        XCTAssertEqual(error, .requestTimedOut("turn/start"))
    }
    guard case .disconnected = await events.next() else {
        return XCTFail("Expected timeout to disconnect the corrupt session")
    }
}

func testCancelledRequestRemovesItsContinuation() async throws {
    let transport = TestRPCTransport()
    var outgoing = transport.outgoing.makeAsyncIterator()
    let server = CodexAppServer(transport: transport, requestTimeout: .seconds(1))
    try await completeHandshake(server: server, transport: transport, outgoing: &outgoing)

    let turn = Task { try await server.startTurn(threadId: "thread", text: "hello") }
    let outgoingValue = await outgoing.next()
    guard case let .request(id, _, _) = try RPCMessageCodec.decode(try XCTUnwrap(outgoingValue)) else {
        return XCTFail("Expected turn/start")
    }
    turn.cancel()
    do {
        _ = try await turn.value
        XCTFail("Expected cancellation")
    } catch is CancellationError {}

    await transport.receive(
        try RPCWireEncoder.response(
            id: id,
            result: .object(["turn": .object(["id": .string("late")])])
        )
    )
}
```

- [ ] **Step 2: Write a failing malformed-message shutdown test**

Start a pending turn, feed `Data("not-json".utf8)`, and assert both that the turn fails with a transport-closed error and that `.disconnected` is published. The old implementation only emits `.compatibilityError` and leaves the turn pending.

- [ ] **Step 3: Run focused tests and verify RED**

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' -derivedDataPath build -only-testing:DesktopPetTests/CodexAppServerTests
```

Expected: compilation fails because `requestTimeout` and `requestTimedOut` do not exist.

- [ ] **Step 4: Track each pending continuation with its deadline task**

Replace the continuation-only dictionary with:

```swift
private struct PendingRequest {
    let method: String
    let continuation: CheckedContinuation<JSONValue, any Error>
    let timeoutTask: Task<Void, Never>
}

private var pending: [RPCID: PendingRequest] = [:]
private let requestTimeout: Duration
```

Initialize `requestTimeout` to `.seconds(30)`. Wrap `request` in `withTaskCancellationHandler`; register the continuation before sending, start one deadline task, and route completion, RPC failure, send failure, cancellation, shutdown, and timeout through one `finishRequest(id:result:)` helper that removes the entry, cancels its deadline task, and resumes exactly once.

On timeout, finish the timed-out request with `CodexBridgeError.requestTimedOut(method)`, then call `shutDown(..., publish: true)` to fail every other pending request and discard any late response from the uncertain connection.

- [ ] **Step 5: Treat malformed lines as fatal**

Replace the compatibility-only catch in `handle(_ event:)` with a call to `shutDown` using the same detailed incompatibility message and `publish: true`. Do not continue the reader loop as connected after an undecodable line.

- [ ] **Step 6: Remove the version subprocess**

Remove `VersionProvider`, the `versionProvider` property, and `CodexCLI.version`. After the initialize response, parse the first semantic version substring from `result["userAgent"]` using a regular-expression search for `\d+\.\d+\.\d+`; set `detectedVersion` from that value before constructing `ConnectionInfo` and compatibility warnings.

Update tests and `CodexAppServer.live()` to use `CodexAppServer(transport:)` with no version closure.

- [ ] **Step 7: Run focused and full tests and verify GREEN**

Run the focused command from Step 3, then the full test command.

Expected: timeout, cancellation, malformed framing, existing handshake, out-of-order correlation, and child-exit tests all pass.

- [ ] **Step 8: Commit Task 4**

```bash
git add DesktopPet/Bridge/CodexAppServer.swift DesktopPet/Bridge/ProcessRPCTransport.swift DesktopPetTests/CodexAppServerTests.swift
git commit -m "fix: recover from stalled RPC requests"
```

---

### Task 5: Final verification

**Files:**
- Verify only; modify only if a failure is directly caused by Tasks 1-4.

**Interfaces:**
- Confirms the complete app/test target remains buildable for Debug and Release.

- [ ] **Step 1: Check scope and whitespace**

```bash
git status --short --branch
git diff --check dffeb1a
git diff --stat dffeb1a
```

Expected: only the approved spec, plan, P1 production files, and focused tests changed; no whitespace errors.

- [ ] **Step 2: Run the complete test suite from a clean build directory**

```bash
xcodebuild clean -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' -derivedDataPath build-verification
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' -derivedDataPath build-verification
```

Expected: every test passes with zero failures.

- [ ] **Step 3: Run static analysis**

```bash
xcodebuild analyze -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' -derivedDataPath build
```

Expected: `** ANALYZE SUCCEEDED **` and no project-code warnings.

- [ ] **Step 4: Build Release**

```bash
xcodebuild build -project DesktopPet.xcodeproj -scheme DesktopPet -configuration Release -destination 'generic/platform=macOS' -derivedDataPath build
```

Expected: `** BUILD SUCCEEDED **` and no project-code warnings.

- [ ] **Step 5: Review the final diff and commit any verification-only correction**

```bash
git diff dffeb1a -- DesktopPet DesktopPetTests docs/superpowers
git status --short --branch
```

Expected: clean worktree after any directly required correction is committed; no P2 or unrelated edits.
