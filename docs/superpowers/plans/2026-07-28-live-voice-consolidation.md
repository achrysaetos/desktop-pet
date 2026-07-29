# Live Voice Consolidation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Reduce live voice to a small, reliable Start/Mute/End implementation while fixing remote ordering, startup lifetime, and event buffering defects.

**Architecture:** `CodexAppServer` returns a remote-session handle only after the start request is written, so teardown cannot race a later start onto the wire. `LiveVoiceCoordinator` owns one session context with one startup task, one absolute deadline, and one idempotent local-first teardown. The dedicated nonpersistent media WebView remains the WebRTC boundary, but uses public typed APIs, one bounded disposal path, and one canonical JavaScript module.

**Tech Stack:** Swift 6, SwiftUI/AppKit, WebKit, JSON-RPC over the existing Codex app-server transport, WebRTC in a local module script, XCTest, Node's built-in test runner.

## Global Constraints

- Support macOS 14 and the exact audited stable `codex-cli 0.145.0` V3 protocol.
- Add no dependency, second app-server, transcript store, native WebRTC library, credential path, or Desktop Pet voice persistence.
- Retain explicit Start, Mute/Unmute, End, remote audio, accessible controls, native fallback End, text fallback, and local-first teardown.
- Ignore transcript notifications in v1; do not infer speaking from transcript timing.
- Keep the requested-close-or-reconnect fence because close notifications have no session identity.
- Use deterministic clocks and admission gates; do not use `Task.yield()` repetition as a correctness assertion.
- Delete obsolete process documents and generated resource machinery from the final product tree.

---

### Task 1: Ordered realtime admission and backpressured events

**Files:**
- Modify: `DesktopPet/Voice/LiveVoiceModels.swift`
- Modify: `DesktopPet/Bridge/CodexAppServer.swift`
- Modify: `DesktopPet/Protocol/CodexRealtimeModels.swift`
- Modify: `DesktopPet/Protocol/CodexModels.swift`
- Modify: `DesktopPetTests/CodexAppServerTests.swift`
- Modify: `DesktopPetTests/CodexRealtimeMapperTests.swift`

**Interfaces:**
- Produces:

```swift
protocol LiveVoiceRemoteSession: Sendable {
    func waitUntilStarted() async throws
    func stop() async throws
}

protocol LiveVoiceRemoteServing: Sendable {
    func openRealtime(
        threadID: String,
        offerSDP: String
    ) async throws -> any LiveVoiceRemoteSession
}
```

- `CodexAppServer.openRealtime` returns only after `thread/realtime/start` has been accepted by `RPCTransport.send`.
- `LiveVoiceRemoteSession.stop()` writes `thread/realtime/stop` through the same server after that admission.

- [ ] **Step 1: Write the failing admission-order test**

Add a transport that suspends the start write. Call `openRealtime`, request teardown concurrently, release the write, then assert decoded wire methods equal:

```swift
[
    "thread/realtime/start",
    "thread/realtime/stop",
]
```

- [ ] **Step 2: Run the focused bridge test and verify RED**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexAppServerTests
```

Expected: FAIL because the current API exposes independent start and stop calls and cannot prove admission order.

- [ ] **Step 3: Implement the minimal remote-session handle**

Split request creation into admission and result waiting. Use the existing transport's serialization; remove the generic writer generation, queued-write drain, lifecycle observer, and production hooks that exist only for those tests.

Replace `OrderedEventDispatcher` with awaited handler delivery from the transport callback. Transcript notifications map to `.ignored`; terminal and control events remain backpressured and non-droppable.

- [ ] **Step 4: Run bridge and mapper tests and verify GREEN**

Run the bridge command above plus:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexRealtimeMapperTests
```

- [ ] **Step 5: Commit**

```sh
git add DesktopPet/Bridge DesktopPet/Protocol DesktopPet/Voice/LiveVoiceModels.swift \
  DesktopPetTests/CodexAppServerTests.swift DesktopPetTests/CodexRealtimeMapperTests.swift
git commit -m "refactor: order realtime session admission"
```

### Task 2: One bounded voice-session lifecycle

**Files:**
- Modify: `DesktopPet/Voice/LiveVoiceCoordinator.swift`
- Modify: `DesktopPet/Voice/LiveVoiceModels.swift`
- Modify: `DesktopPet/Session/PetSession.swift`
- Replace: `DesktopPetTests/LiveVoiceCoordinatorTests.swift`
- Modify: `DesktopPetTests/PetSessionTests.swift`
- Modify: `DesktopPetTests/LiveVoiceIntegrationTests.swift`

**Interfaces:**
- Consumes: `LiveVoiceRemoteServing.openRealtime`.
- Produces: the existing coordinator entry points `start`, `setMuted`, `end`, and realtime/media event consumers.
- `LiveVoicePresentation` contains only `state`; `LiveVoiceState` has no `.speaking` case.

- [ ] **Step 1: Write failing startup-deadline tests**

Use the controllable sleeper to cover:

```swift
func testStartupDeadlineEndsNeverReadyMediaHost()
func testStartupDeadlineReleasesCaptureWhenNoCaptureEventArrives()
```

Both assert a terminal failure, local disposal, and no remote start after expiry.

- [ ] **Step 2: Write the failing adversarial teardown test**

Use a remote double whose `openRealtime` admission is suspended. Start, End, release admission, then assert local disposal precedes remote stop and stop occurs exactly once.

- [ ] **Step 3: Run coordinator tests and verify RED**

Run:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests
```

- [ ] **Step 4: Replace the task-owner/barrier graph**

Represent one call with one private session context:

```swift
@MainActor
private final class Session {
    let generation: UInt64
    let threadID: String
    let host: any VoiceMediaHosting
    let remote: any LiveVoiceRemoteServing
    var admission: Task<Result<any LiveVoiceRemoteSession, any Error>, Never>?
    var remoteSession: (any LiveVoiceRemoteSession)?
    var milestones: Set<StartupMilestone> = []
    var startupTask: Task<Void, Never>?
    var deadlineTask: Task<Void, Never>?
    var teardownTask: Task<Void, Never>?
    var requestedClose = false
    var retainedFailure: VoiceFailure?
}
```

Start the absolute deadline when Start is accepted. Make End mark the session stopping, stop and dispose local media, await any in-flight admission, stop the returned remote session once, then await requested close or the bounded stop deadline. Remove task-owner tokens, caption accumulators, speaking-tail tasks, duplicate barriers, and scheduler-yield fences.

- [ ] **Step 5: Run coordinator, session, and integration tests and verify GREEN**

Run the coordinator command, then:

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/PetSessionTests \
  -only-testing:DesktopPetTests/LiveVoiceIntegrationTests
```

- [ ] **Step 6: Commit**

```sh
git add DesktopPet/Voice DesktopPet/Session \
  DesktopPetTests/LiveVoiceCoordinatorTests.swift \
  DesktopPetTests/PetSessionTests.swift \
  DesktopPetTests/LiveVoiceIntegrationTests.swift
git commit -m "refactor: consolidate live voice lifecycle"
```

### Task 3: Small typed media host and canonical runtime

**Files:**
- Modify: `DesktopPet/Voice/VoiceWebViewHost.swift`
- Modify: `VoiceResources/Voice/voice.html`
- Modify: `VoiceResources/Voice/voice-runtime.mjs`
- Delete: `VoiceResources/Voice/voice-page.mjs`
- Delete: `VoiceResources/scripts/generate-voice-html.mjs`
- Modify: `DesktopPet.xcodeproj/project.pbxproj`
- Replace: `DesktopPetTests/VoiceWebViewHostTests.swift`
- Delete: `DesktopPetTests/VoiceBuildConfigurationTests.swift`
- Modify: `VoiceTests/voice-runtime.test.mjs`
- Delete: `VoiceTests/voice-package.test.mjs`

**Interfaces:**
- `VoiceMediaHosting.stopAndDispose()` returns one idempotent bounded `Task<Result<Void, VoiceMediaHostError>, Never>`.
- Runtime bridge events remain `captureStarted`, `peerState`, `captureStopped`, and `failure`.

- [ ] **Step 1: Write failing focused host tests**

Add tests proving:

- a bridge failure message over 8 KiB is rejected;
- `stopAndDispose` is idempotent;
- a cleanup timeout destroys the WebView and returns `captureDidNotRelease`;
- only `voice.html` and `voice-runtime.mjs` are required.

- [ ] **Step 2: Run host and JavaScript tests and verify RED**

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests
node --test VoiceTests/voice-runtime.test.mjs
```

- [ ] **Step 3: Implement the typed host**

Call:

```swift
await webView.setMicrophoneCaptureState(state)
try await webView.callAsyncJavaScript(
    body,
    arguments: arguments,
    in: nil,
    contentWorld: .page
)
```

Use a 16 KiB total bridge bound and 8 KiB control fields. Remove selector dispatch, `unsafeBitCast`, display-capture monkeypatching, exact directory inventory, pending-operation wrappers, and multiple public cleanup paths. Preserve the one-shot permission gate, origin/frame/world checks, CSP, navigation denial, and forced destruction fallback.

Load `voice-runtime.mjs` directly from `voice.html` with `script-src 'self'`. Move the 20-line page bootstrap into the module behind a browser-environment guard. Remove the always-out-of-date Node build phase.

- [ ] **Step 4: Run host, JavaScript, and build tests and verify GREEN**

Run the focused commands above, then:

```sh
xcodebuild build -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

- [ ] **Step 5: Commit**

```sh
git add DesktopPet/Voice/VoiceWebViewHost.swift DesktopPet.xcodeproj \
  VoiceResources VoiceTests DesktopPetTests
git commit -m "refactor: simplify live voice media host"
```

### Task 4: Remove captions and inferred speaking without losing controls

**Files:**
- Modify: `DesktopPet/Conversation/ConversationLiveVoiceControls.swift`
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift`
- Modify: `DesktopPet/Conversation/ConversationAccessibility.swift`
- Modify: `DesktopPet/Conversation/ConversationPanelController.swift`
- Modify: `DesktopPet/Character/CharacterCoordinator.swift`
- Modify: `DesktopPet/Character/CharacterInteraction.swift`
- Modify: `DesktopPet/Character/CharacterStateAdapter.swift`
- Modify: associated focused tests under `DesktopPetTests`

**Interfaces:**
- The conversation model exposes one label and the applicable Start, Mute/Unmute, or End action.
- Explicit mute and unmute intents call `setMuted(true)` and `setMuted(false)` respectively.

- [ ] **Step 1: Change focused tests to the minimal control contract**

Assert that idle exposes Start, active exposes Mute and End, muted exposes Unmute and End, failure exposes its bounded message and Start only when retry is allowed, and native fallback End remains available.

- [ ] **Step 2: Run control, accessibility, and character tests and verify RED**

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationLiveVoiceControlsTests \
  -only-testing:DesktopPetTests/ConversationAccessibilityTests \
  -only-testing:DesktopPetTests/CharacterStateAdapterTests
```

- [ ] **Step 3: Remove caption and speaking projections**

Delete caption rows, announcement tracking, caption layout expansion, transcript-driven character state, and the 300 ms speaking tail. Keep accessible labels and explicit control intents.

- [ ] **Step 4: Run focused UI and character tests and verify GREEN**

Run the focused command above plus `ConversationPanelTests`, `CharacterInteractionTests`, and `CharacterPanelTests`.

- [ ] **Step 5: Commit**

```sh
git add DesktopPet/Conversation DesktopPet/Character DesktopPetTests
git commit -m "refactor: reduce live voice presentation"
```

### Task 5: Remove obsolete verification and process artifacts

**Files:**
- Delete: `docs/superpowers/plans/2026-07-27-live-voice-mode.md`
- Delete: `docs/superpowers/specs/2026-07-27-live-voice-mode-design.md`
- Delete before final merge: `docs/superpowers/plans/2026-07-28-live-voice-consolidation.md`
- Modify: `README.md`
- Modify: `docs/live-voice-release-checklist.md`
- Consolidate: voice-related XCTest files

- [ ] **Step 1: Delete tests of removed machinery**

Remove writer-lifecycle observers, source-text PBX/CSP parsers, tests of scripted fakes, caption permutations, speaking-tail timing matrices, and yield-based repetition. Retain one deterministic test for each acceptance criterion.

- [ ] **Step 2: Update maintained documentation**

Document only the retained behavior, exact Codex compatibility gate, upstream diagnostic retention caveat, local-development signing scope, and manual TCC/release checks.

- [ ] **Step 3: Confirm the final scope is materially smaller**

Run:

```sh
git diff --stat 817ebbb2eff802a065bef64337f11565d894c121..HEAD
wc -l DesktopPet/Voice/*.swift DesktopPetTests/*Voice*.swift
```

Production plus resource additions should be substantially below the previous approximately 6,600 lines, with no plan/spec process dump in the final tree.

- [ ] **Step 4: Commit**

```sh
git add -A docs README.md DesktopPetTests
git commit -m "docs: consolidate live voice verification"
```

### Task 6: Full verification and review

**Files:**
- Modify only files required by failures demonstrated during verification.

- [ ] **Step 1: Run JavaScript verification**

```sh
node --test VoiceTests/voice-runtime.test.mjs
```

- [ ] **Step 2: Run the full Xcode test suite**

```sh
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
```

- [ ] **Step 3: Run static and repository checks**

```sh
git diff --check
git status --short
rg -n 'unsafeBitCast|setMicrophoneCaptureState:completionHandler:|Task\\.yield\\(\\)|voice-page|generate-voice-html|LiveVoiceCaption|case speaking' \
  DesktopPet DesktopPetTests VoiceResources VoiceTests DesktopPet.xcodeproj
```

Expected: no live-voice implementation match for any removed mechanism.

- [ ] **Step 4: Perform adversarial review**

Review remote ordering, absolute startup lifetime, local-first teardown, bounded event delivery, WebKit trust boundaries, text fallback, and deletion scope. Resolve only findings that affect the acceptance criteria or introduce clear correctness/security regressions.

- [ ] **Step 5: Commit verification fixes**

```sh
git add -A
git commit -m "fix: complete live voice consolidation"
```

- [ ] **Step 6: Push the branch and update the draft PR**

```sh
git push -u origin codex/live-voice-consolidation
```

Update the draft PR with the simplified architecture, retained behavior, removed scope, and exact verification results.
