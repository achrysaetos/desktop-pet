# Live Voice Simplification Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Reduce live voice to a small, explicit, behavior-focused implementation while fixing the known restart, backpressure, disclosure, and WebKit reliability defects.

**Architecture:** Keep the existing transport → app-server → session → coordinator → WebKit host → WebRTC runtime flow. Remove duplicate queues, test-only production hooks, parallel lifecycle flags, unused bundled sources, and UI policy wrappers; retain one state authority and one bounded effect boundary per layer.

**Tech Stack:** Swift 6, SwiftUI, AppKit, WebKit, XCTest, JavaScript ES modules, Node's built-in test runner, Xcode 16/macOS 14 deployment target.

## Global Constraints

- Support only the exact stable Codex `0.145.0` V3 realtime protocol.
- Preserve ordinary text fallback whenever live voice is unavailable.
- Add no third-party media, networking, state-machine, or testing dependency.
- Keep raw audio out of Desktop Pet native state and JSONL.
- Keep SDP, captions, realtime identifiers, and voice errors out of Desktop Pet persistence and logging.
- Preserve the existing stock-Codex SQLite logging disclosure.
- Treat the repository, local unsigned app bundle, local user, and configured Codex installation as trusted for this local-build target.
- Treat exact version checks as compatibility checks, not executable authentication.
- Do not add partial runtime signing, digest, or plugin-directory hardening.
- Keep P2 cleanup out of a correctness task unless it blocks the simpler architecture.
- Preserve all four startup milestones, the 20-second negotiation deadline, the 2-second confirmed-stop deadline, local-first media shutdown, requested-close/deadline/reset restart gating, and no automatic restart.
- Preserve the dedicated nonpersistent WebView, one-shot exact-document microphone permission, structured SDP calls, bounded bridge values, native plus JavaScript release verification, and terminal host disposal.
- Every behavior change follows red-green-refactor. Pure structural deletion uses the smallest existing characterization suite and may not add source-inspection tests.
- Each task must leave its focused tests green and must commit only its scoped files.

---

### Task 1: Fix the same-thread abnormal-close restart barrier

**Files:**
- Modify: `DesktopPet/Voice/LiveVoiceCoordinator.swift:1428-1490`
- Modify: `DesktopPetTests/LiveVoiceCoordinatorTests.swift:2082-2148`

**Interfaces:**
- Consumes: existing `RemoteTeardownContext.stopEnqueued`, `requestedCloseSeen`, `remoteBarrier`, and `reduceRemoteClose`.
- Produces: the invariant that abnormal close cannot make a same-thread retry safe; only solicited requested-close, deadline, no-start proof, or connection reset settles remote ownership.

- [ ] **Step 1: Replace the immediate-retry test with the failing barrier regression**

Use the existing `VoiceCoordinatorHarness` and replace the retry-permitted expectation with:

```swift
func testAbnormalCloseBlocksRetryUntilSolicitedRequestedClose() async {
    let harness = VoiceCoordinatorHarness()
    let host = await beginRemoteRequest(harness)
    harness.remote.resolveStart(.success(()))
    await Task.yield()

    harness.coordinator.consume(
        .closed(threadID: "thread-1", reason: .other("mystery")),
        selectedThreadID: "thread-1"
    )
    await eventually { harness.remote.stopRequests == ["thread-1"] }
    host.resolveLocalStop(.success(()))
    harness.remote.resolveStop(.success(()))

    XCTAssertFalse(
        harness.coordinator.start(
            context: startContext(),
            remote: harness.remote
        )
    )
    harness.coordinator.consume(
        .closed(threadID: "thread-1", reason: .requested),
        selectedThreadID: "thread-1"
    )
    await eventually {
        guard case let .failed(failure) = harness.coordinator.state else {
            return false
        }
        return failure.retryGate == .allowed
    }
    XCTAssertTrue(
        harness.coordinator.start(
            context: startContext(),
            remote: harness.remote
        )
    )
}
```

Add a table variant covering `.requested`, `.transportClosed`, `.error`, `.other(nil)`, and `.other("mystery")` as unsolicited reasons.

- [ ] **Step 2: Run the regression and verify RED**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests/testAbnormalCloseBlocksRetryUntilSolicitedRequestedClose
```

Expected: FAIL because the coordinator publishes a retryable failure and accepts the new start before `closed(requested)`.

- [ ] **Step 3: Make abnormal close retain remote ownership**

Change `reduceRemoteClose` so only a requested close observed after `stopEnqueued` settles:

```swift
if reason == .requested, teardown.stopEnqueued {
    teardown.requestedCloseSeen = true
    remoteTeardown = teardown
    settleRemoteBarrier(generation: teardown.generation)
    return
}

let failure = sanitizedFailure(
    message: closeFailureMessage(reason),
    retryGate: .allowed
)
teardown.observedAbnormalClose = failure
remoteTeardown = teardown
if state != .stopping {
    beginAuthoritativeTeardown(
        reason: .failure(failure),
        resetAvailability: nil
    )
}
```

Do not call `settleRemoteBarrier` in the abnormal branch. Preserve the recorded failure so a later solicited requested close yields `.failed(...allowed)`, while the deadline upgrades it to `.reconnectRequired`.

- [ ] **Step 4: Run the coordinator suite**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests
```

Expected: all coordinator tests pass, including updated abnormal-close expectations.

- [ ] **Step 5: Commit**

```sh
git add DesktopPet/Voice/LiveVoiceCoordinator.swift \
  DesktopPetTests/LiveVoiceCoordinatorTests.swift
git commit -m "fix: retain voice restart barrier after abnormal close"
```

---

### Task 2: Restore ordered JSONL backpressure

**Files:**
- Modify: `DesktopPet/Bridge/CodexAppServer.swift:38-90`
- Modify: `DesktopPet/Bridge/CodexAppServer.swift:500-540`
- Delete from: `DesktopPet/Bridge/CodexAppServer.swift:1021-1092`
- Modify: `DesktopPetTests/CodexAppServerTests.swift:914-1055`
- Modify: `DesktopPetTests/CodexAppServerTests.swift:1157-1225`

**Interfaces:**
- Consumes: `ProcessRPCTransport` already awaits each `RPCTransportEvent` handler.
- Produces: `CodexAppServer.publish(_:connectionEpoch:) async`, directly awaiting the connection-epoch-bound application handler with no second queue.

- [ ] **Step 1: Rewrite the dispatcher test as a failing backpressure test**

Store the handler directly and assert the transport callback remains suspended:

```swift
func testTransportCallbackWaitsForApplicationReduction() async throws {
    let transport = TestRPCTransport()
    var outgoing = transport.outgoing.makeAsyncIterator()
    let server = CodexAppServer(transport: transport)
    let gate = AsyncEventGate()
    let completion = CompletionState()

    try await completeHandshake(
        server: server,
        transport: transport,
        outgoing: &outgoing
    ) { event in
        if case .agentDelta = event {
            await gate.wait()
        }
    }

    let delivery = Task {
        await transport.receive(
            try! RPCWireEncoder.notification(
                method: "item/agentMessage/delta",
                params: .object([
                    "threadId": .string("thread"),
                    "turnId": .string("turn"),
                    "itemId": .string("item"),
                    "delta": .string("first"),
                ])
            )
        )
        await completion.markComplete()
    }
    await gate.waitUntilEntered()
    XCTAssertFalse(await completion.isComplete)

    await gate.open()
    await delivery.value
    XCTAssertTrue(await completion.isComplete)
    await server.disconnect()
}
```

Retain an ordered burst assertion and connection-epoch stale callback assertion. Delete tests whose only requirement is replacing a blocked dispatcher or rejecting reconnect while its terminal event is detached.

- [ ] **Step 2: Run the new test and verify RED**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexAppServerTests/testTransportCallbackWaitsForApplicationReduction
```

Expected: FAIL because `OrderedEventDispatcher.enqueue` returns before the blocked handler completes.

- [ ] **Step 3: Replace `OrderedEventDispatcher` with direct awaited publication**

Store:

```swift
private var eventHandler: (@Sendable (CodexEvent) async -> Void)?
private var eventHandlerEpoch: UInt64?
```

On connect, bind both values. Publish with:

```swift
private func publish(
    _ event: CodexEvent,
    connectionEpoch: UInt64
) async {
    guard
        eventHandlerEpoch == connectionEpoch,
        isCallbackEpochActive(connectionEpoch),
        let eventHandler
    else { return }
    await eventHandler(event)
}
```

Await every call from transport handling. During shutdown, retain the handler through the awaited `.disconnected` publication, then clear it if the epoch still matches. Remove `OrderedEventDispatcher`, its lock, queue, terminal special case, and reconnect rejection.

- [ ] **Step 4: Run AppServer and transport suites**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexAppServerTests \
  -only-testing:DesktopPetTests/ProcessTransportSupportTests
```

Expected: all selected tests pass and the ordered burst remains lossless.

- [ ] **Step 5: Commit**

```sh
git add DesktopPet/Bridge/CodexAppServer.swift \
  DesktopPetTests/CodexAppServerTests.swift
git commit -m "fix: restore backpressure for Codex events"
```

---

### Task 3: Require a versioned first-use logging disclosure

**Files:**
- Modify: `DesktopPet/Session/PetPreferences.swift`
- Modify: `DesktopPet/Voice/LiveVoiceModels.swift`
- Modify: `DesktopPet/Session/PetSession.swift:145-175`
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift:26-40`
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift:373-383`
- Modify: `DesktopPetTests/PetPreferencesTests.swift`
- Modify: `DesktopPetTests/PetSessionTests.swift`

**Interfaces:**
- Produces: `LiveVoiceDisclosure.currentID`, `PetPreferences.voiceDisclosureID`, `PetSession.needsVoiceDisclosure`, and `PetSession.acceptVoiceDisclosure()`.
- Consumes: `PetSession.startVoice()` remains the sole method that can arm the coordinator.

- [ ] **Step 1: Add failing persistence and start-gate tests**

Add:

```swift
func testVoiceDisclosureIdentifierDefaultsNilAndRoundTrips() throws {
    let defaults = try XCTUnwrap(
        UserDefaults(suiteName: "DesktopPetTests.\(UUID().uuidString)")
    )
    let store = UserDefaultsPetPreferencesStore(defaults: defaults)
    XCTAssertNil(store.load().voiceDisclosureID)

    var preferences = store.load()
    preferences.voiceDisclosureID = LiveVoiceDisclosure.currentID
    store.save(preferences)

    XCTAssertEqual(
        store.load().voiceDisclosureID,
        "codex-0.145.0-sqlite-v1"
    )
}
```

In `PetSessionTests`, create an eligible connected session and assert:

```swift
XCTAssertTrue(session.needsVoiceDisclosure)
XCTAssertFalse(session.startVoice())
XCTAssertTrue(harness.hosts.isEmpty)

session.acceptVoiceDisclosure()

XCTAssertFalse(session.needsVoiceDisclosure)
XCTAssertTrue(session.startVoice())
XCTAssertEqual(harness.hosts.count, 1)
```

- [ ] **Step 2: Run the two tests and verify RED**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/PetPreferencesTests/testVoiceDisclosureIdentifierDefaultsNilAndRoundTrips \
  -only-testing:DesktopPetTests/PetSessionTests/testVoiceStartRequiresVersionedDisclosure
```

Expected: compile failure because the disclosure fields and APIs do not exist.

- [ ] **Step 3: Implement the smallest persisted disclosure gate**

Define:

```swift
enum LiveVoiceDisclosure {
    static let currentID = "codex-0.145.0-sqlite-v1"
}
```

Add `voiceDisclosureID: String?` to `PetPreferences`, its initializer, store key, load, and save.

Add to `PetSession`:

```swift
var needsVoiceDisclosure: Bool {
    preferences.voiceDisclosureID != LiveVoiceDisclosure.currentID
}

func acceptVoiceDisclosure() {
    preferences.voiceDisclosureID = LiveVoiceDisclosure.currentID
    preferencesStore.save(preferences)
}
```

Guard `startVoice()` with `guard !needsVoiceDisclosure else { return false }`.

- [ ] **Step 4: Present disclosure before Start or Retry**

Add one `@State private var showsVoiceDisclosure = false`. For `.start` and `.retry`, either call `session.startVoice()` or show a native alert. The Continue action must call:

```swift
session.acceptVoiceDisclosure()
_ = session.startVoice()
```

The alert message must state:

```text
Desktop Pet keeps live media and captions in memory. Stock Codex 0.145.0 may save SDP, transcripts, and realtime/output payloads in its diagnostic SQLite database. Delegated turns keep their normal Codex persistence. Cancel does not request microphone access.
```

The session-level regression is the authority that proves any start attempt
before acceptance cannot create a media host. Do not add a SwiftUI inspection
framework or a source-text assertion for the alert.

- [ ] **Step 5: Run focused suites and commit**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/PetPreferencesTests \
  -only-testing:DesktopPetTests/PetSessionTests
```

Then:

```sh
git add DesktopPet/Session/PetPreferences.swift \
  DesktopPet/Voice/LiveVoiceModels.swift \
  DesktopPet/Session/PetSession.swift \
  DesktopPet/Conversation/ConversationSurfaceView.swift \
  DesktopPetTests/PetPreferencesTests.swift \
  DesktopPetTests/PetSessionTests.swift
git commit -m "feat: disclose Codex voice logging before capture"
```

---

### Task 4: Use the typed WebKit capture API

**Files:**
- Modify: `DesktopPet/Voice/VoiceWebViewHost.swift:75-165`
- Modify: `DesktopPetTests/VoiceWebViewHostTests.swift:900-970`
- Modify: `DesktopPetTests/VoiceWebViewHostTests.swift:1293-1335`

**Interfaces:**
- Preserves: `VoiceWebViewOperating.setMicrophoneCaptureState(_:) async`.
- Removes: selector lookup, C calling convention alias, raw method lookup, and `unsafeBitCast`.

- [ ] **Step 1: Run the capture-release characterization tests**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests/testStopStartsScriptReleaseEvenWhenNativeMutationIsHungAndTimesOut \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests/testRepeatedStopIsIdempotentAndSuccessfulReleaseRetainsTransport \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests/testConcreteOperationsDoNotRetainWebViewAcrossHungJavaScript
```

Expected: PASS before the mechanical API replacement. These are the behavior lock; do not add a source-text assertion.

- [ ] **Step 2: Replace the ABI-unsafe implementation**

Delete `VoiceSetMicrophoneCaptureStateImplementation`, the selector, and the continuation wrapper. Implement:

```swift
func setMicrophoneCaptureState(_ state: WKMediaCaptureState) async {
    guard let webView else { return }
    await webView.setMicrophoneCaptureState(state)
}
```

Do not change `VoiceLocalReleaseAttempt`: native `.none` verification and script acknowledgement remain required.

- [ ] **Step 3: Run the focused host suite**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests
```

Expected: all host tests pass.

- [ ] **Step 4: Verify the unsafe API is gone**

Run:

```sh
rg -n 'unsafeBitCast|method\\(for:|setMicrophoneCaptureStateSelector|VoiceSetMicrophoneCaptureStateImplementation' \
  DesktopPet/Voice/VoiceWebViewHost.swift
```

Expected: no matches.

- [ ] **Step 5: Commit**

```sh
git add DesktopPet/Voice/VoiceWebViewHost.swift \
  DesktopPetTests/VoiceWebViewHostTests.swift
git commit -m "refactor: use typed WebKit microphone cleanup"
```

---

### Task 5: Add one canonical automated gate

**Files:**
- Create: `scripts/check`
- Modify: `README.md`
- Modify: `docs/live-voice-release-checklist.md`

**Interfaces:**
- Produces: executable `scripts/check` as the repository-wide automated gate.
- Consumes: both Node voice suites, DesktopPet Swift tests, Release build, and `Character` checks.

- [ ] **Step 1: Add the initially failing gate script**

Create with:

```sh
#!/bin/sh
set -eu

node --test VoiceTests/*.test.mjs

xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  CODE_SIGNING_ALLOWED=NO

xcodebuild build \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -configuration Release \
  CODE_SIGNING_ALLOWED=NO

(
  cd Character
  npm run check
)
```

Mark it executable with `chmod +x scripts/check`.

- [ ] **Step 2: Run the gate and capture the first real failure**

Run:

```sh
./scripts/check
```

Expected: either complete success or one concrete environment/build failure. If it fails, fix only the command or declared build input responsible; do not weaken any suite.

- [ ] **Step 3: Document exactly one automated command**

In `README.md`, replace partial test instructions with `./scripts/check`. In the release checklist, link the automated gate and leave microphone hardware, TCC, routes, real backend, Instruments, and SQLite observation as manual items.

- [ ] **Step 4: Re-run the gate**

Run:

```sh
./scripts/check
```

Expected: exit 0.

- [ ] **Step 5: Commit**

```sh
git add scripts/check README.md docs/live-voice-release-checklist.md
git commit -m "build: add canonical repository check"
```

---

### Task 6: Resolve one Codex executable for probe and launch

**Files:**
- Modify: `DesktopPet/Bridge/ProcessRPCTransport.swift:244-310`
- Modify: `DesktopPet/Bridge/CodexLaunchPolicy.swift`
- Modify: `DesktopPetTests/ProcessTransportSupportTests.swift`
- Modify: `DesktopPetTests/CodexLaunchPolicyTests.swift`

**Interfaces:**
- Produces: one standardized, symlink-resolved executable URL used for both the version probe and `Process.executableURL`.
- Preserves: exact version classification, five-second probe timeout, verified realtime launch profile, and unverified text fallback.

- [ ] **Step 1: Add a failing probe/launch identity test**

Create a real executable, a symlink to it, and capture the URL given to the
injected probe:

```swift
func testProbeAndLaunchUseTheSameResolvedExecutable() async throws {
    let target = try TemporaryExecutable(
        body: """
        #!/bin/sh
        printf '{"launched":true}\\n'
        while :; do /bin/sleep 1; done
        """
    )
    let link = try TemporarySymlink(target: target.url)
    defer {
        link.remove()
        target.remove()
    }
    let observed = URLRecorder()
    let transport = ProcessRPCTransport(
        executableURL: link.url,
        workingDirectoryURL: target.url.deletingLastPathComponent(),
        environmentProvider: { [:] },
        versionProbe: { url, _ in
            await observed.record(url)
            return .verified
        }
    )

    _ = try await transport.start { _ in }
    await transport.stop()

    XCTAssertEqual(
        await observed.value,
        target.url.resolvingSymlinksInPath().standardizedFileURL
    )
}
```

`TemporarySymlink` creates and removes one test-only symbolic link using
`FileManager.createSymbolicLink(at:withDestinationURL:)`.

- [ ] **Step 2: Run the test and verify RED**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ProcessTransportSupportTests/testProbeAndLaunchUseTheSameResolvedExecutable
```

Expected: FAIL because the probe currently receives the configured symlink
URL rather than the resolved launch URL.

- [ ] **Step 3: Resolve once and use the result throughout startup**

At the beginning of `ProcessRPCTransport.start`, after lifecycle admission:

```swift
let launchExecutableURL = executableURL
    .resolvingSymlinksInPath()
    .standardizedFileURL
```

Use `launchExecutableURL` for the executable check, `versionProbe`, and
`child.executableURL`. Do not add a hash, signature, or team-ID check. Keep
the initialized user-agent check as the second compatibility gate.

- [ ] **Step 4: Run launch and transport suites**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexLaunchPolicyTests \
  -only-testing:DesktopPetTests/ProcessTransportSupportTests
```

Expected: all selected tests pass.

- [ ] **Step 5: Commit**

```sh
git add DesktopPet/Bridge/ProcessRPCTransport.swift \
  DesktopPet/Bridge/CodexLaunchPolicy.swift \
  DesktopPetTests/ProcessTransportSupportTests.swift \
  DesktopPetTests/CodexLaunchPolicyTests.swift
git commit -m "refactor: pin Codex probe and launch path"
```

---

### Task 7: Collapse AppServer writer machinery

**Files:**
- Modify: `DesktopPet/Bridge/CodexAppServer.swift`
- Modify: `DesktopPetTests/CodexAppServerTests.swift`

**Interfaces:**
- Consumes: direct awaited publication from Task 2.
- Produces: one connection-epoch-bound FIFO write path with no production test observers or writer lifecycle events.
- Preserves: start-before-stop ordering, request-local realtime timeout/cancellation, ordinary fatal timeout, reconnect fencing, and one compensating stop.

- [ ] **Step 1: Add behavior-first FIFO and reconnect tests without observers**

Retain or rewrite tests to observe transport bytes:

```swift
let start = Task {
    try await server.startRealtime(threadID: "thread", offerSDP: "offer")
}
let stop = Task {
    try await server.stopRealtime(threadID: "thread")
}

let first = try RPCMessageCodec.decode(try XCTUnwrap(await outgoing.next()))
let second = try RPCMessageCodec.decode(try XCTUnwrap(await outgoing.next()))
XCTAssertEqual([first.method, second.method], [
    "thread/realtime/start",
    "thread/realtime/stop",
])
```

Add a reconnect test that suspends the old transport send, starts shutdown, and proves no old bytes reach the replacement connection. Do not pass observers into `CodexAppServer`.

- [ ] **Step 2: Run the behavior tests before refactoring**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexAppServerTests/testRealtimeStartThenStopAreWrittenInFIFOOrderWhileStartResponseIsPending \
  -only-testing:DesktopPetTests/CodexAppServerTests/testReconnectWaitsForOldWriterAndFencesItsQueuedBytesFromTheNewGeneration
```

Expected: PASS as characterization.

- [ ] **Step 3: Remove production scheduling hooks and duplicate result types**

Delete:

```swift
CodexWriterLifecycleEvent
requestCompletionObserver
writerLifecycleObserver
nextWriterID
activeWriterID
```

Replace `RequestResult` and `WriteResult` with:

```swift
private actor AsyncOneShot<Value: Sendable> {
    private enum State {
        case pending
        case waiting(CheckedContinuation<Value, any Error>)
        case resolved(Result<Value, any Error>)
    }

    private var state: State = .pending

    func wait() async throws -> Value {
        switch state {
        case .pending:
            return try await withCheckedThrowingContinuation {
                state = .waiting($0)
            }
        case let .resolved(result):
            return try result.get()
        case .waiting:
            preconditionFailure("AsyncOneShot supports one waiter")
        }
    }

    func succeed(_ value: Value) {
        resolve(.success(value))
    }

    func fail(_ error: any Error) {
        resolve(.failure(error))
    }

    private func resolve(_ result: Result<Value, any Error>) {
        switch state {
        case .pending:
            state = .resolved(result)
        case let .waiting(continuation):
            state = .resolved(result)
            continuation.resume(with: result)
        case .resolved:
            break
        }
    }
}
```

If the existing writer task can be reduced safely, keep:

```swift
private var queuedWrites: ArraySlice<QueuedWrite> = []
private var writeDrainTask: Task<Void, Never>?
private var writerGeneration: UInt64 = 0
```

Use `popFirst()` rather than `removeFirst()`. Do not redesign generic queued-request cancellation in this task.

- [ ] **Step 4: Delete observer-driven tests and run AppServer suite**

Remove tests and test helpers that assert writer IDs, worker-start events, or completion observers. Preserve externally observable order, timeout, cancellation, epoch, and shutdown tests.

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexAppServerTests
```

Expected: all AppServer tests pass with no production observer hooks.

- [ ] **Step 5: Commit**

```sh
git add DesktopPet/Bridge/CodexAppServer.swift \
  DesktopPetTests/CodexAppServerTests.swift
git commit -m "refactor: simplify Codex write serialization"
```

---

### Task 8: Simplify voice resource packaging and browser policy

**Files:**
- Move: `VoiceResources/Voice/voice-runtime.mjs` to `VoiceResources/Source/voice-runtime.mjs`
- Move: `VoiceResources/Voice/voice-page.mjs` to `VoiceResources/Source/voice-page.mjs`
- Modify: `VoiceResources/scripts/generate-voice-html.mjs`
- Modify: `VoiceResources/Voice/voice.html`
- Modify: `VoiceTests/voice-package.test.mjs`
- Modify: `VoiceTests/voice-runtime.test.mjs`
- Modify: `DesktopPet.xcodeproj/project.pbxproj`
- Modify: `DesktopPet/Voice/VoiceWebViewHost.swift`
- Modify: `DesktopPetTests/VoiceBuildConfigurationTests.swift`
- Modify: `DesktopPetTests/VoiceWebViewHostTests.swift`

**Interfaces:**
- Produces: source modules under `VoiceResources/Source`, one generated executable bundle resource at `VoiceResources/Voice/voice.html`, and declared Xcode generator inputs/outputs.
- Preserves: deterministic CSP hash, no network access, tested runtime, and exact bundled document loading.

- [ ] **Step 1: Rewrite package tests to describe one bundled artifact**

Add failing assertions:

```js
test("bundles only generated voice.html", async () => {
  const entries = await readdir(voiceBundleDirectory);
  assert.deepEqual(entries.sort(), ["voice.html"]);
});

test("generator writes deterministic output from explicit inputs", async () => {
  const first = await generateToTemporaryOutput();
  const second = await generateToTemporaryOutput();
  assert.equal(first, second);
  assert.match(first, /script-src 'sha256-/);
});
```

Delete symlink/plugin-directory attack matrices. Retain CSP hash validation and script-end escaping.

- [ ] **Step 2: Run package tests and verify RED**

Run:

```sh
node --test VoiceTests/voice-package.test.mjs
```

Expected: FAIL because the bundle directory still contains the two `.mjs` siblings and the generator mutates a fixed source-tree output.

- [ ] **Step 3: Move sources and make generation explicit**

The generator CLI becomes:

```sh
node VoiceResources/scripts/generate-voice-html.mjs \
  --runtime VoiceResources/Source/voice-runtime.mjs \
  --page VoiceResources/Source/voice-page.mjs \
  --output VoiceResources/Voice/voice.html \
  --check
```

Use ordinary `readFile`, deterministic transform, SHA-256 CSP generation, and either `writeFile(output)` or byte comparison for `--check`. Remove exact directory inventory, `O_NOFOLLOW`, atomic source-tree replacement, and broad import/export token scanning.

Update runtime tests to import from `VoiceResources/Source`.

- [ ] **Step 4: Simplify native resource lookup and Xcode wiring**

`VoiceWebViewHost.resourceURL(in:)` resolves only:

```swift
bundle.url(
    forResource: "voice",
    withExtension: "html",
    subdirectory: "Voice"
)
```

Require a standardized file URL and expected filename. Remove exact sibling and symlink inventory checks. Xcode copies only `VoiceResources/Voice/voice.html`; the generator phase declares its two sources and generator as inputs and the HTML as output, without `alwaysOutOfDate = 1`.

Keep one built-bundle test proving the HTML and microphone usage description exist. Remove fixed project-object-ID assertions.

- [ ] **Step 5: Run resource, host, and build checks; commit**

Run:

```sh
node --test VoiceTests/*.test.mjs
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/VoiceBuildConfigurationTests \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests
xcodebuild build -project DesktopPet.xcodeproj -scheme DesktopPet \
  -configuration Release CODE_SIGNING_ALLOWED=NO
```

Then:

```sh
git add VoiceResources VoiceTests DesktopPet.xcodeproj/project.pbxproj \
  DesktopPet/Voice/VoiceWebViewHost.swift \
  DesktopPetTests/VoiceBuildConfigurationTests.swift \
  DesktopPetTests/VoiceWebViewHostTests.swift
git commit -m "refactor: bundle one generated voice document"
```

---

### Task 9: Reduce the WebKit host to its real trust boundary

**Files:**
- Modify: `DesktopPet/Voice/VoiceWebViewHost.swift`
- Modify: `DesktopPetTests/VoiceWebViewHostTests.swift`
- Modify: `DesktopPetTests/CharacterWebViewHostTests.swift`

**Interfaces:**
- Preserves: `VoiceMediaHosting` and `VoiceMediaViewMounting`.
- Produces: a narrow `VoiceWebViewOperating` used only for JavaScript calls and capture-state mutation, one readiness continuation, compact bridge decoding, and minimal navigation/UI denial.

- [ ] **Step 1: Add focused policy and release tests**

Retain a pure capture-policy table proving that only the exact armed
main-frame microphone request is granted. Add one real delegate smoke for
microphone provenance and one real built-page smoke.

Replace exact JavaScript body assertions with:

```swift
let invocation = VoiceJavaScriptCommand.applyAnswer(
    generation: 7,
    sdp: "answer"
).invocation
XCTAssertEqual(invocation.arguments["generation"] as? String, "7")
XCTAssertEqual(invocation.arguments["sdp"] as? String, "answer")
XCTAssertFalse(invocation.body.contains("answer"))
```

Retain stop timeout, idempotence, pending-answer cancellation, process termination, and deallocation tests.

- [ ] **Step 2: Run the focused host suite before refactoring**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests \
  -only-testing:DesktopPetTests/CharacterWebViewHostTests
```

Expected: PASS as the behavior lock.

- [ ] **Step 3: Remove unreachable browser framework code**

Remove:

- exact directory inventory already superseded by Task 8;
- multiple-waiter readiness;
- duplicate pending-operation booleans;
- full `WKDownloadDelegate` tracking;
- dialog, open-panel, and authentication helpers not reachable after exact-page navigation denial;
- display-capture bootstrap mutation only after the capture-policy smoke proves `.display`, `.camera`, and combined types are denied.

Keep navigation cancellation, `createWebViewWith -> nil`, one-shot microphone permission, weak handler, structured commands, native/script release gate, AirPlay denial, and noninteractive mount.

Set the bridge envelope from actual field caps:

```swift
static let maximumBridgeMessageBytes = 16 * 1024
```

Stale generation/document messages remain ignored; current valid-document malformed messages remain bounded and nonlogging.

- [ ] **Step 4: Consolidate host tests**

Delete direct simulations of every unreachable delegate method, exact display-guard source checks, duplicate inventory cases, and redundant pending-operation variants. Keep 16–25 behavior tests covering the retained boundary.

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests \
  -only-testing:DesktopPetTests/CharacterWebViewHostTests
```

Expected: all selected tests pass.

- [ ] **Step 5: Commit**

```sh
git add DesktopPet/Voice/VoiceWebViewHost.swift \
  DesktopPetTests/VoiceWebViewHostTests.swift \
  DesktopPetTests/CharacterWebViewHostTests.swift
git commit -m "refactor: narrow the voice WebKit host"
```

---

### Task 10: Replace coordinator flag graphs with explicit phases

**Files:**
- Modify: `DesktopPet/Voice/LiveVoiceCoordinator.swift`
- Modify: `DesktopPet/Voice/LiveVoiceModels.swift`
- Modify: `DesktopPetTests/LiveVoiceCoordinatorTests.swift`

**Interfaces:**
- Produces nested coordinator types `Phase`, `SessionContext`, `StopContext`, `Milestones`, and `RemoteDisposition`.
- Preserves public `LiveVoiceState`, `LiveVoicePresentation`, coordinator methods, timers, captions, mute, and teardown wait APIs.

- [ ] **Step 1: Add phase-independent public behavior tables**

Create or retain a table that drives these four public inputs in every
permutation:

```swift
[
    StartupAction.requestAccepted,
    .started,
    .answerApplied,
    .peerConnected,
]
```

Use the existing test-only `StartupAction` and `perform(_:harness:host:)`
helper. Assert the public state remains `.connecting` until all four inputs
have been driven and then becomes `.listening` or `.muted`.

Add one table covering end from requesting, connecting, listening, speaking,
muted, failed, and stopping. Assert only public state, local-stop count,
remote-stop count, restart gate, and terminal completion—never task-owner
tokens.

- [ ] **Step 2: Run the public behavior suite before refactoring**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests
```

Expected: PASS as the characterization boundary.

- [ ] **Step 3: Introduce the associated-value phase**

Use nested types:

```swift
private struct Milestones: OptionSet {
    let rawValue: UInt8
    static let requestAccepted = Self(rawValue: 1 << 0)
    static let startedValidated = Self(rawValue: 1 << 1)
    static let answerApplied = Self(rawValue: 1 << 2)
    static let peerConnected = Self(rawValue: 1 << 3)
    static let ready: Self = [
        .requestAccepted,
        .startedValidated,
        .answerApplied,
        .peerConnected,
    ]
}

private enum RemoteDisposition {
    case noStartSent
    case startMayHaveBeenSent
    case awaitingRequestedClose
    case settled
    case unknown
}

private enum Phase {
    case unavailable(LiveVoiceUnavailableReason)
    case idle
    case starting(SessionContext)
    case active(SessionContext)
    case stopping(StopContext)
    case failed(VoiceFailure)
}
```

`SessionContext` owns thread ID, optional session ID, host, remote service,
milestones, mute state, and generation. `StopContext` owns retained session
identity, remote disposition, one failure, local completion, terminal
completion, and deadline kind.

Derive `LiveVoicePresentation` from `Phase`; do not maintain duplicate public
and internal lifecycle authority.

- [ ] **Step 4: Collapse effect ownership**

Replace `TaskOwner` pairs and 110 lines of clearing helpers with:

```swift
private enum EffectKey: Hashable {
    case startup
    case answer
    case negotiationDeadline
    case remoteDeadline
    case localStop
    case remoteStop
    case hostClose
    case caption
    case speakingTail
    case mute
}

private var effects: [EffectKey: Task<Void, Never>] = [:]
```

Each completion checks generation and the expected phase/session identity.
Caption and speaking effects also check their revision. Remove `HostTeardown`
when the host's idempotent cleanup task is sufficient. Replace three generic
barriers with stop-context completion flags and the existing public wait APIs.

Do not combine local and remote completion: local privacy release remains
independently awaitable.

- [ ] **Step 5: Remove implementation-coupled tests, run suite, and commit**

Delete tests that manually construct 13 internal phases, assert task-owner
clearing, or poll solely for private task scheduling. Retain generation
rejection, four milestones, deadlines, caption semantics, mute, deinit
cleanup, local-first stop, requested-close barrier, connection reset, and
failure precedence.

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests \
  -only-testing:DesktopPetTests/LiveVoiceIntegrationTests
```

Then:

```sh
git add DesktopPet/Voice/LiveVoiceCoordinator.swift \
  DesktopPet/Voice/LiveVoiceModels.swift \
  DesktopPetTests/LiveVoiceCoordinatorTests.swift
git commit -m "refactor: make voice lifecycle phases explicit"
```

---

### Task 11: Consolidate session eligibility and presentation plumbing

**Files:**
- Modify: `DesktopPet/Session/PetSession.swift`
- Modify: `DesktopPet/Voice/LiveVoiceModels.swift`
- Modify: `DesktopPet/Conversation/ConversationLiveVoiceControls.swift`
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift`
- Modify: `DesktopPet/Conversation/ConversationAccessibility.swift`
- Modify: `DesktopPet/Character/CharacterInteraction.swift`
- Modify: `DesktopPet/Character/CharacterCoordinator.swift`
- Modify: `DesktopPet/DesktopPetApp.swift`
- Modify: `DesktopPetTests/PetSessionTests.swift`
- Modify: `DesktopPetTests/ConversationLiveVoiceControlsTests.swift`
- Modify: `DesktopPetTests/ConversationAccessibilityTests.swift`
- Modify: `DesktopPetTests/CharacterInteractionTests.swift`
- Modify: `DesktopPetTests/CharacterStateAdapterTests.swift`
- Modify: `DesktopPetTests/DesktopPetAppTests.swift`

**Interfaces:**
- Produces: one `VoiceStartEligibility` value from `PetSession`.
- Preserves: disabled reasons, controls, captions, final-only announcements, collapsed-menu mute/end, character speaking, lifecycle teardown, and quit ordering.

- [ ] **Step 1: Add a failing shared-eligibility table**

Define the desired API in tests:

```swift
enum VoiceStartEligibility: Equatable {
    case eligible(threadID: String)
    case unavailable(LiveVoiceUnavailableReason)
    case blocked(String)
}
```

Table-test disconnected, no task, switching, submitting, active ordinary turn,
and eligible states. Assert `PetSession.voiceStartEligibility` and the
conversation control help derive from the same value.

- [ ] **Step 2: Run the eligibility test and verify RED**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/PetSessionTests/testVoiceStartEligibilityIsTheSinglePolicyAuthority
```

Expected: compile failure because `VoiceStartEligibility` and
`voiceStartEligibility` do not exist.

- [ ] **Step 3: Implement one eligibility authority**

Compute the typed result in `PetSession`. Pass an eligible thread and remote
service to the coordinator; let the coordinator guard only phase, mount, and
availability. Delete duplicate connection/thread/turn checks from
`ConversationLiveVoiceInputs` and the coordinator start context.

Render controls and help directly from this result and
`LiveVoicePresentation`. Remove caption-row/layout wrapper DTOs that merely
copy presentation fields.

- [ ] **Step 4: Simplify lifecycle and status wrappers**

Build collapsed status-menu items directly from current presentation and call
`PetSession.toggleVoiceMute()` or `endVoice()`. Remove protocols and
dispatchers used only as test seams.

Keep final-only accessibility announcements and semantic character speaking.
Inline normal end-reason policy where no telemetry distinction exists.

For thread/folder replacement, use the coordinator's existing local wait API:

```swift
liveVoice.end(reason: .selectionChange)
await liveVoice.waitForLocalMediaStop()
let candidate = try await operation()
```

Do not await the remote deadline. `voiceStartEligibility` remains blocked while
the coordinator retains remote ownership.

- [ ] **Step 5: Run presentation/session suites and commit**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/PetSessionTests \
  -only-testing:DesktopPetTests/ConversationLiveVoiceControlsTests \
  -only-testing:DesktopPetTests/ConversationAccessibilityTests \
  -only-testing:DesktopPetTests/CharacterInteractionTests \
  -only-testing:DesktopPetTests/CharacterStateAdapterTests \
  -only-testing:DesktopPetTests/DesktopPetAppTests
```

Then:

```sh
git add DesktopPet DesktopPetTests
git commit -m "refactor: consolidate live voice presentation policy"
```

---

### Task 12: Collapse integration support and duplicate test matrices

**Files:**
- Modify: `DesktopPetTests/Support/ScriptedRPCTransport.swift`
- Modify: `DesktopPetTests/LiveVoiceIntegrationTests.swift`
- Modify: `DesktopPetTests/CodexAppServerTests.swift`
- Modify: `DesktopPetTests/PetSessionTests.swift`
- Modify: `DesktopPetTests/VoiceWebViewHostTests.swift`
- Modify: `DesktopPetTests/ConversationLiveVoiceControlsTests.swift`
- Modify: `DesktopPetTests/CharacterPanelTests.swift`
- Modify: `DesktopPetTests/VoiceBuildConfigurationTests.swift`
- Modify: `VoiceTests/voice-package.test.mjs`
- Modify: `VoiceTests/voice-runtime.test.mjs`

**Interfaces:**
- Produces: a small actor-backed scripted transport, five cross-layer integration tests, and behavior-focused outer suites.
- Consumes: the simpler production boundaries from Tasks 7–11.

- [ ] **Step 1: Replace the test transport framework**

Use one request recorder and one inbound continuation:

```swift
actor ScriptedRPCTransport: RPCTransport {
    private(set) var sent: [Data] = []
    private var handler: (@Sendable (RPCTransportEvent) async -> Void)?
    private let startInfo = RPCTransportStartInfo(
        launchMode: .realtimeV3,
        preflight: .verified
    )

    func start(
        handler: @escaping @Sendable (RPCTransportEvent) async -> Void
    ) async throws -> RPCTransportStartInfo {
        self.handler = handler
        return startInfo
    }

    func send(_ data: Data) async throws {
        sent.append(data)
    }

    func emit(_ message: RPCMessage) async throws {
        let data: Data
        switch message {
        case let .response(id, result):
            data = try RPCWireEncoder.response(id: id, result: result)
        case let .failure(id, error):
            data = try RPCWireEncoder.failure(id: id, error: error)
        case let .request(id, method, params):
            data = try RPCWireEncoder.request(
                id: id,
                method: method,
                params: params
            )
        case let .notification(method, params):
            data = try RPCWireEncoder.notification(
                method: method,
                params: params
            )
        }
        await handler?(.line(data))
    }
}
```

Use explicit continuations for the few tests that must suspend writes. Remove
the demand mailbox, real deadlines, transport-self tests, and one-second
polling.

- [ ] **Step 2: Retain exactly five integration paths**

Keep:

1. full happy path;
2. teardown while answer application is pending;
3. voice-local failure while text remains usable;
4. remote unknown followed by reconnect;
5. privacy plus delegated turn and native approval continuity.

Delete startup permutations and outcome matrices already covered by
coordinator/AppServer unit tests.

- [ ] **Step 3: Consolidate outer suites**

Table-drive equivalent cases, remove fixed Xcode object-ID parsing, exact
JavaScript source duplication, private `Mirror` inspection, and tests of
deleted production observers/wrappers. Replace fixed `Task.yield()` loops and
real 25 ms races with explicit continuations.

Do not delete a test until its invariant is named in an existing retained
test.

- [ ] **Step 4: Run the complete canonical gate**

Run:

```sh
./scripts/check
```

Expected: exit 0 with both Node suites, all Swift tests, Release build, and
Character checks passing.

- [ ] **Step 5: Measure scope and commit**

Run:

```sh
git diff --numstat b843381..HEAD -- DesktopPet VoiceResources
git diff --numstat b843381..HEAD -- DesktopPetTests VoiceTests
rg -c 'func test|test\\(' DesktopPetTests/*Voice*Tests.swift VoiceTests/*.test.mjs
git diff --check
```

Record actual totals in the task report. Treat 3,400–3,900 production/resource
lines and 7,000–8,000 test/support lines as review targets, not reasons to
remove essential behavior.

Then:

```sh
git add DesktopPetTests VoiceTests
git commit -m "test: consolidate live voice behavior coverage"
```

---

### Task 13: Final cross-layer verification and documentation

**Files:**
- Inspect and modify when inaccurate: `README.md`
- Inspect and modify when inaccurate: `docs/live-voice-release-checklist.md`

**Interfaces:**
- Consumes: all prior tasks.
- Produces: verified implementation, accurate documentation, clean diff, and a manual-release handoff with no false completeness claims.

- [ ] **Step 1: Run the complete automated gate from a clean state**

Run:

```sh
git status --short
./scripts/check
```

Expected: clean status before the command and exit 0.

- [ ] **Step 2: Verify required source invariants**

Run:

```sh
rg -n 'OrderedEventDispatcher|CodexWriterLifecycleEvent|writerLifecycleObserver|requestCompletionObserver|unsafeBitCast|setMicrophoneCaptureStateSelector' DesktopPet DesktopPetTests
```

Expected: no matches.

Run:

```sh
find VoiceResources/Voice -maxdepth 1 -type f -print
```

Expected: only `VoiceResources/Voice/voice.html`.

- [ ] **Step 3: Review the acceptance checklist**

Confirm through retained tests and code review:

- exact `0.145.0` gating and text fallback;
- four startup milestones;
- ordered backpressured events;
- local-first capture release;
- abnormal-close same-thread barrier;
- requested-close/deadline/reset behavior;
- no automatic restart;
- versioned disclosure before microphone arming;
- structured SDP and bounded bridge values;
- text, delegated turn, and approval continuity;
- no Desktop Pet persistence/logging of voice payloads;
- collapsed controls, captions, accessibility, and character semantics.

- [ ] **Step 4: Update only inaccurate documentation**

Keep upstream `call_id_not_found`, physical microphone/TCC/routes, Instruments,
and SQLite observation as manual release items. Do not claim those checks were
performed unless they were actually performed.

- [ ] **Step 5: Commit documentation corrections or record that none were needed**

If documentation changed:

```sh
git add README.md docs/live-voice-release-checklist.md
git commit -m "docs: update live voice verification"
```

If documentation was already accurate, do not create an empty commit.
