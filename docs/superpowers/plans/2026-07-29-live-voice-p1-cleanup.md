# Live Voice P1 Cleanup Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Bound native WebKit microphone cleanup and realtime transport-write admission without changing successful live-voice behavior.

**Architecture:** Keep the existing host and app-server boundaries. The WebKit wrapper uses the completion-handler API so a suspended mutation owns no WebView, while the existing app-server request deadline conditionally retires an epoch only when its realtime write is still queued or in flight.

**Tech Stack:** Swift 6, AppKit, WebKit, XCTest, macOS 26 SDK, Codex 0.145.0 V3 JSON-RPC.

## Global Constraints

- Preserve the exact Codex 0.145.0 V3 protocol and epoch-bound realtime handle.
- Preserve local-first teardown and the independent late-Stop obligation.
- Preserve request-local timeout behavior after realtime write admission.
- Add no dependency, generic timeout abstraction, queue, or teardown barrier.
- Write and run each regression test before its production change.
- Keep final maintained guidance in `docs/live-voice-architecture.md`; remove this temporary plan and its design spec from the final tree.

---

### Task 1: Release the WebView Across a Hung Native Microphone Mutation

**Files:**

- Modify: `DesktopPet/Voice/VoiceWebViewHost.swift:118-167`
- Modify: `DesktopPet/Voice/VoiceWebViewHost.swift:779-824`
- Test: `DesktopPetTests/VoiceWebViewHostTests.swift:761-792`
- Test: `DesktopPetTests/VoiceWebViewHostTests.swift:1085-1123`
- Test: `DesktopPetTests/VoiceWebViewHostTests.swift:1410-1490`

**Interfaces:**

- Consumes: `VoiceWebViewOperating.setMicrophoneCaptureState(_:) async`
- Produces: the same interface, implemented through
  `WKWebView.setMicrophoneCaptureState(_:completionHandler:)`
- Preserves: `VoiceMediaHostError.captureDidNotRelease` and the existing
  cleanup deadline

- [ ] **Step 1: Add the real-WebView retention regression**

Add this test next to
`testConcreteOperationsDoNotRetainWebViewAcrossHungJavaScript`:

```swift
func testConcreteCaptureMutationDoesNotRetainWebViewWhileCompletionIsPending() async throws {
    let controller = VoiceCaptureMutationController()
    var webView: VoiceHangingCaptureWebView? = VoiceHangingCaptureWebView(
        frame: NSRect(x: 0, y: 0, width: 1, height: 1),
        configuration: WKWebViewConfiguration()
    )
    webView?.mutationController = controller
    let weakWebView = VoiceWeakWebViewBox(webView)
    let operations = VoiceWebViewOperations(
        webView: try XCTUnwrap(webView)
    )
    let mutation = Task { @MainActor in
        await operations.setMicrophoneCaptureState(.none)
    }
    await waitUntil { controller.states == [.none] }

    webView = nil
    for _ in 0..<100 where weakWebView.value != nil {
        await Task.yield()
    }

    XCTAssertNil(weakWebView.value)
    controller.resumeAll()
    await mutation.value
}
```

Add these test-only helpers near `VoiceOperationsFake`:

```swift
@MainActor
private final class VoiceCaptureMutationController {
    private(set) var states: [WKMediaCaptureState] = []
    private var completions: [@MainActor @Sendable () -> Void] = []

    func hold(
        state: WKMediaCaptureState,
        completion: (@MainActor @Sendable () -> Void)?
    ) {
        states.append(state)
        guard let completion else { return }
        completions.append(completion)
    }

    func resumeAll() {
        let completions = self.completions
        self.completions.removeAll()
        for completion in completions {
            completion()
        }
    }
}

@MainActor
private final class VoiceHangingCaptureWebView: WKWebView {
    var mutationController: VoiceCaptureMutationController?

    override func setMicrophoneCaptureState(
        _ state: WKMediaCaptureState,
        completionHandler: (@MainActor @Sendable () -> Void)? = nil
    ) {
        mutationController?.hold(
            state: state,
            completion: completionHandler
        )
    }
}
```

- [ ] **Step 2: Change the local-release expectation to direct `.none`**

In `testStopStartsScriptReleaseEvenWhenNativeMutationIsHungAndTimesOut`,
change the first requested state assertion to:

```swift
XCTAssertEqual(fixture.operations.captureStateRequests.first, .none)
```

Change the two successful-release request arrays in
`testStopDuringPendingStartBeginsReleaseAndSuppressesLateOffer` from
`[.muted, .none]` to:

```swift
[.none]
```

- [ ] **Step 3: Run the two regressions and verify RED**

Run outside the outer sandbox:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath "$PWD/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests/testConcreteCaptureMutationDoesNotRetainWebViewWhileCompletionIsPending \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests/testStopStartsScriptReleaseEvenWhenNativeMutationIsHungAndTimesOut
```

Expected:

- The weak-reference test fails because the async WebKit call retains its
  receiver.
- The local-release test fails because the first state is `.muted`.

- [ ] **Step 4: Implement the non-retaining completion-handler wrapper**

Replace `VoiceWebViewOperations.setMicrophoneCaptureState` with:

```swift
func setMicrophoneCaptureState(_ state: WKMediaCaptureState) async {
    await withCheckedContinuation { continuation in
        guard let webView else {
            continuation.resume()
            return
        }
        webView.setMicrophoneCaptureState(
            state,
            completionHandler: {
                continuation.resume()
            }
        )
    }
}
```

The completion closure must not reference `webView` or `self`.

- [ ] **Step 5: Request `.none` directly**

Replace the native mutation task in `performLocalRelease` with:

```swift
Task { @MainActor [weak operations, weak attempt] in
    guard let operations, let attempt else { return }
    await operations.setMicrophoneCaptureState(.none)
    attempt.nativeMutationFinished()
}
```

- [ ] **Step 6: Verify GREEN and run the host suite**

Run the focused command from Step 3, then:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath "$PWD/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests
```

Expected: focused regressions and the complete host suite pass.

- [ ] **Step 7: Commit Task 1**

```bash
git add DesktopPet/Voice/VoiceWebViewHost.swift DesktopPetTests/VoiceWebViewHostTests.swift
git commit -m "fix: release hung voice WebView capture"
```

---

### Task 2: Fence Realtime Writes That Miss Admission Deadline

**Files:**

- Modify: `DesktopPet/Bridge/CodexAppServer.swift:359-428`
- Modify: `DesktopPet/Bridge/CodexAppServer.swift:473-523`
- Modify: `DesktopPet/Bridge/CodexAppServer.swift:650-698`
- Modify: `DesktopPet/Bridge/CodexAppServer.swift:1108-1118`
- Test: `DesktopPetTests/CodexAppServerTests.swift:308-451`

**Interfaces:**

- Consumes: the existing `requestTimeout`, `QueuedWrite.requestID`,
  `writerGeneration`, `beginShutdown`, and connection epoch
- Produces: realtime-aware timeout policy that distinguishes pending write
  admission from an admitted request awaiting a response
- Preserves: `openRealtime`, `LiveVoiceRemoteSession`, and public error types

- [ ] **Step 1: Add the stalled-admission regression**

Add this test after `testRealtimeHandleWaitsForStartWriteAdmission`:

```swift
func testRealtimeWriteAdmissionTimeoutFencesConnectionEpoch() async throws {
    let sendController = TestSendController()
    let transport = TestRPCTransport(
        startInfo: Self.realtimeStartInfo,
        sendController: sendController
    )
    var outgoing = transport.outgoing.makeAsyncIterator()
    let server = CodexAppServer(
        transport: transport,
        requestTimeout: .milliseconds(20)
    )
    let events = CodexEventRecorder()
    try await completeRealtimeHandshake(
        server: server,
        transport: transport,
        outgoing: &outgoing,
        eventHandler: { await events.record($0) }
    )
    _ = await events.next()

    await sendController.suspendNextSend()
    let openFinished = expectation(
        description: "stalled realtime admission finishes"
    )
    let open = Task {
        defer { openFinished.fulfill() }
        try await server.openRealtime(
            threadID: "thread-stalled",
            offerSDP: "offer"
        )
    }
    let data = await sendController.waitForSuspendedData()
    guard case let .request(id, method, _) =
        try RPCMessageCodec.decode(data)
    else {
        return XCTFail("Expected suspended realtime Start")
    }
    XCTAssertEqual(method, "thread/realtime/start")

    await fulfillment(of: [openFinished], timeout: 0.2)
    await sendController.resumeSuspendedSends()
    do {
        _ = try await open.value
        XCTFail("Expected admission timeout to retire the connection")
        await server.disconnect()
        return
    } catch let error as CodexBridgeError {
        XCTAssertEqual(
            error,
            .transportClosed(
                "Codex request 'thread/realtime/start' timed out."
            )
        )
    }

    guard case .disconnected = await events.next() else {
        return XCTFail("Expected timed-out admission to disconnect")
    }
    XCTAssertEqual(await transport.stopCallCount, 1)

    await transport.receive(
        try RPCWireEncoder.response(id: id, result: .object([:])),
        handlerAt: 0
    )
    do {
        _ = try await server.listModels()
        XCTFail("Expected retired epoch to remain disconnected")
    } catch let error as CodexBridgeError {
        XCTAssertEqual(error, .notConnected)
    }
}
```

- [ ] **Step 2: Run the regression and verify RED**

Run outside the outer sandbox:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath "$PWD/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexAppServerTests/testRealtimeWriteAdmissionTimeoutFencesConnectionEpoch
```

Expected: the test times out or fails because the response deadline removes
only the pending response and never fulfills the stalled write receipt. The
test resumes the fake send after its bounded XCTest expectation so the RED run
does not leave an unbounded task.

- [ ] **Step 3: Make the realtime timeout policy explicit**

Replace `RequestTimeoutPolicy.requestOnly` with:

```swift
case realtime
```

Pass `.realtime` from `admitRealtimeRequest`.

- [ ] **Step 4: Detect pending admission at the deadline**

Add this actor-isolated helper next to the writer methods:

```swift
private func realtimeWriteAdmissionIsPending(
    id: RPCID,
    connectionEpoch: UInt64
) -> Bool {
    guard connectionPhase.epoch == connectionEpoch else { return false }
    if
        let inFlightWrite,
        inFlightWrite.writerGeneration == writerGeneration,
        inFlightWrite.requestID == id
    {
        return true
    }
    return queuedWrites.contains {
        $0.writerGeneration == writerGeneration && $0.requestID == id
    }
}
```

- [ ] **Step 5: Retire the epoch only when admission is still pending**

At the start of `timeOutRequest`, after validating the pending request and
before awaiting `finishRequest`, capture:

```swift
let realtimeAdmissionTimedOut: Bool
switch request.timeoutPolicy {
case .disconnect:
    realtimeAdmissionTimedOut = false
case .realtime:
    realtimeAdmissionTimedOut = realtimeWriteAdmissionIsPending(
        id: id,
        connectionEpoch: connectionEpoch
    )
}
```

Then use this switch after failing the response promise:

```swift
switch request.timeoutPolicy {
case .disconnect:
    await shutDown(
        message: error.localizedDescription,
        publish: true,
        connectionEpoch: connectionEpoch
    )
case .realtime:
    if realtimeAdmissionTimedOut {
        await shutDown(
            message: error.localizedDescription,
            publish: true,
            connectionEpoch: connectionEpoch
        )
    }
}
```

Capturing the pending-admission state before the cross-actor result failure is
intentional: if admission is not proven at the deadline, shutdown conservatively
retires the epoch even if the transport completes immediately afterward.

- [ ] **Step 6: Verify stalled admission and admitted-response behavior**

Run:

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath "$PWD/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexAppServerTests/testRealtimeWriteAdmissionTimeoutFencesConnectionEpoch \
  -only-testing:DesktopPetTests/CodexAppServerTests/testRealtimeStartTimeoutIsRequestLocalAndLeavesTextRequestsUsable \
  -only-testing:DesktopPetTests/CodexAppServerTests/testRealtimeHandleWaitsForStartWriteAdmission
```

Expected: all three tests pass, proving timeout fencing before admission,
request-local timeout after admission, and no early handle return.

- [ ] **Step 7: Run the complete app-server suite**

```bash
xcodebuild test \
  -project DesktopPet.xcodeproj \
  -scheme DesktopPet \
  -destination 'platform=macOS' \
  -derivedDataPath "$PWD/DerivedData" \
  CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexAppServerTests
```

Expected: the complete app-server suite passes.

- [ ] **Step 8: Commit Task 2**

```bash
git add DesktopPet/Bridge/CodexAppServer.swift DesktopPetTests/CodexAppServerTests.swift
git commit -m "fix: bound realtime write admission"
```

---

### Task 3: Final Documentation and Complete Verification

**Files:**

- Modify: `docs/live-voice-architecture.md`
- Delete: `docs/superpowers/specs/2026-07-29-live-voice-p1-cleanup-design.md`
- Delete: `docs/superpowers/plans/2026-07-29-live-voice-p1-cleanup.md`
- Verify: `scripts/check`

**Interfaces:**

- No code interface change
- Produces: maintained architecture guidance with no temporary process-history
  document in the final tree

- [ ] **Step 1: Update the maintained architecture facts**

In `Remote Admission Contract`, add:

```markdown
If the request deadline expires before writer admission is proven, the
app-server fences and shuts down that connection epoch. After writer admission,
the same deadline remains request-local and does not disconnect text traffic.
```

In `Media Host`, replace the generic native-cleanup sentence with:

```markdown
Native microphone shutdown requests `.none` directly through WebKit's
completion-handler API, so a suspended mutation does not retain the disposable
WebView past the cleanup deadline.
```

- [ ] **Step 2: Remove temporary process documents**

Delete both files with `apply_patch`:

```text
docs/superpowers/specs/2026-07-29-live-voice-p1-cleanup-design.md
docs/superpowers/plans/2026-07-29-live-voice-p1-cleanup.md
```

- [ ] **Step 3: Run the canonical repository gate**

Run outside the outer sandbox:

```bash
./scripts/check
```

Expected:

- Voice Node tests pass.
- The complete Swift/XCTest suite passes.
- Release build succeeds.
- Character tests, typecheck, production verification, and embedded freshness
  pass.

- [ ] **Step 4: Run final structural and hygiene checks**

```bash
find VoiceResources/Voice -maxdepth 1 -type f -print | sort
find docs -type f -print | sort
git diff --check
git status --short
```

Expected:

- Voice resources are exactly `voice.html` and `voice-runtime.mjs`.
- Only `docs/live-voice-architecture.md` and
  `docs/live-voice-release-checklist.md` are live-voice documentation.
- No whitespace error is reported.
- Status contains only the intended maintained-doc modification and temporary
  document deletions before commit.

- [ ] **Step 5: Commit Task 3**

```bash
git add -u docs
git add docs/live-voice-architecture.md
git commit -m "docs: finalize bounded voice cleanup"
git status --short
```

Expected: commit succeeds and the worktree is clean.
