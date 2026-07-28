# Live Voice Mode Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add experimental, full-duplex Codex V3 live voice while preserving Desktop Pet's single app-server, existing thread/turn/approval authority, text fallback, privacy boundaries, and small dependency-free implementation.

**Approved specification:** [`docs/superpowers/specs/2026-07-27-live-voice-mode-design.md`](../specs/2026-07-27-live-voice-mode-design.md)

**Architecture:** `ProcessRPCTransport` performs a bounded exact-version preflight and launches one voice-capable or text-only Codex process. `CodexAppServer` adds only the minimal V3 start/stop RPCs and bounded realtime events. A main-actor `LiveVoiceCoordinator` reduces all logical voice state and owns generation-bound effects. A separate disposable `VoiceWebViewHost` contains microphone capture, `RTCPeerConnection`, the required `oai-events` channel, and remote audio. `PetSession`, the conversation UI, the native status menu, and the character consume semantic state without receiving raw media, SDP, captions, or realtime identifiers.

**Tech Stack:** Swift 6, XCTest, AppKit, SwiftUI, WebKit/WebRTC, ECMAScript modules tested with Node.js 20.19+ or 22.12+, Codex app-server `0.145.0` realtime conversation V3.

## Global Constraints

- Target exact stable Codex `0.145.0`. Never infer experimental compatibility from an older, newer, prerelease, development, or build-suffixed version.
- Keep one Codex app-server and one selected Codex thread. Do not create a second task model, transcript store, approval path, credential path, or media transport.
- Use app-server SDP signaling plus WebRTC media only. Do not add AVFoundation,
  websocket audio chunks, provider API keys, append-text/audio/speech methods,
  voice/model/prompt pickers, or handoff-policy controls.
- Voice-capable launch is exactly `codex --enable realtime_conversation app-server --stdio`; text fallback remains exactly `codex app-server --stdio`.
- Voice initialization adds only `experimentalApi: true` and the exact `thread/realtime/outputAudio/delta` opt-out while preserving `mcpServerOpenaiFormElicitation: true`.
- Realtime start sends only `threadId`, `version: "v3"`, `outputModality: "audio"`, and WebRTC `transport.type`/`transport.sdp`. Realtime stop sends only `threadId`.
- Realtime start/stop timeout and cancellation are request-local. Existing ordinary request timeouts remain connection-fatal.
- Malformed recognized realtime notifications fail only voice. Malformed wire JSON and malformed ordinary known notifications retain existing connection-fatal behavior.
- Ordered JSONL delivery must never await WebKit or a second app-server request from inside the event callback. Realtime reduction is synchronous and effects run in coordinator-owned tasks.
- Apply `RealtimeLimits` at every native/JavaScript boundary: SDP 256 KiB, caption per role 32 KiB, backend error 8 KiB, close reason/session ID 1 KiB, role 64 bytes, complete script message 272 KiB.
- Keep microphone, remote audio, SDP, realtime captions, and realtime session IDs out of Desktop Pet preferences, response history, logs, analytics, crash breadcrumbs, and character messages.
- Override `RUST_LOG=warn` only for the voice-capable child. Explicitly disclose that stock Codex `0.145.0` independently writes trace-level realtime payloads to its SQLite log database; never edit that database.
- Local capture teardown always starts before remote stop cleanup. End is idempotent, sends at most one realtime stop, and does not call `turn/interrupt`.
- Do not restart voice automatically after failure, wake, reconnect, or WebKit/process recovery.
- Keep `CharacterWebViewHost` capture denial unchanged. Voice uses a dedicated nonpersistent host with one-shot, main-frame, exact-document, microphone-only permission.
- Do not bump Desktop Pet's internal character protocol version. Only ordinary assistant streaming OR semantic live assistant speech feeds `CharacterSnapshot.isStreaming`.
- macOS deployment target remains 14.0. Add no third-party runtime dependency.

---

## Planned file structure

### New production files

- `DesktopPet/Bridge/CodexLaunchPolicy.swift` — exact stable-version parsing, preflight result, launch selection, and transport start metadata.
- `DesktopPet/Protocol/CodexRealtimeModels.swift` — typed realtime events, mapping outcome, and bounded/sanitized protocol text policy.
- `DesktopPet/Voice/LiveVoiceModels.swift` — availability, coordinator state, presentation, caption, failure, retry, and lifecycle values.
- `DesktopPet/Voice/LiveVoiceCoordinator.swift` — the sole logical voice state machine, generation filter, milestones, deadlines, caption coalescing, and teardown barrier.
- `DesktopPet/Voice/VoiceWebViewHost.swift` — isolated WebKit configuration, permission policy, native/script bridge, media commands, and local cleanup.
- `DesktopPet/Conversation/ConversationLiveVoiceControls.swift` — pure state-to-control policy for microphone, mute, End, retry, labels, and help.
- `VoiceResources/Voice/voice.html` — strict local media document.
- `VoiceResources/Voice/voice-runtime.mjs` — adapter-driven WebRTC/media lifecycle.
- `VoiceResources/Voice/voice-page.mjs` — browser adapter and narrow native bridge bootstrap.

### New test files

- `DesktopPetTests/CodexLaunchPolicyTests.swift`
- `DesktopPetTests/CodexRealtimeMapperTests.swift`
- `DesktopPetTests/LiveVoiceCoordinatorTests.swift`
- `DesktopPetTests/VoiceWebViewHostTests.swift`
- `DesktopPetTests/ConversationLiveVoiceControlsTests.swift`
- `DesktopPetTests/CharacterPanelTests.swift`
- `DesktopPetTests/DesktopPetAppTests.swift`
- `DesktopPetTests/LiveVoiceIntegrationTests.swift`
- `DesktopPetTests/VoiceBuildConfigurationTests.swift`
- `DesktopPetTests/Support/ScriptedRPCTransport.swift`
- `VoiceTests/voice-runtime.test.mjs`

### Existing files with focused changes

- `DesktopPet/Bridge/RPCTransport.swift` — return bounded launch metadata from `start`.
- `DesktopPet/Bridge/ProcessRPCTransport.swift` — resolve environment once, preflight, select arguments, and override voice stderr filtering.
- `DesktopPet/Bridge/CodexAppServer.swift` — initialize by launch mode, expose realtime start/stop, route realtime-invalid events locally, and distinguish request timeout policy.
- `DesktopPet/Protocol/CodexModels.swift` — add voice availability to `ConnectionInfo` and the two realtime `CodexEvent` cases.
- `DesktopPet/Protocol/CodexRequestFactory.swift` — exact text/voice initialize shapes and minimal realtime request bodies.
- `DesktopPet/Session/PetSession.swift` — own the coordinator, supply eligibility, route events synchronously, and stop voice on selection/connection/termination boundaries.
- `DesktopPet/Character/CharacterPanel.swift` — provide the always-live, noninteractive media-view mount.
- `DesktopPet/Conversation/ConversationComposer.swift` — disable typing during voice and expose testable microphone-control policy.
- `DesktopPet/Conversation/ConversationSurfaceView.swift` — microphone, mute/unmute, end, failure, and bounded caption UI.
- `DesktopPet/Conversation/ConversationPanelController.swift` — observe voice state/captions, announce final captions only, and keep collapse independent from voice.
- `DesktopPet/Conversation/ConversationAccessibility.swift` — role-aware, final-caption-only accessibility announcements.
- `DesktopPet/Character/CharacterInteraction.swift` — dynamic native status-menu voice commands.
- `DesktopPet/Character/CharacterCoordinator.swift` — rebuild status controls and forward sleep/lock lifecycle stops.
- `DesktopPet/Character/CharacterStateAdapter.swift` — combine ordinary response streaming with semantic assistant speech.
- `DesktopPet/DesktopPetApp.swift` — termination waits for local media release before process disconnect and app exit.
- `DesktopPet.xcodeproj/project.pbxproj` — generated Info.plist microphone description in Debug and Release.
- Existing `DesktopPetTests` bridge, session, conversation, character, layout, and transport tests — update constructors and add integration assertions.
- `README.md` — Codex `0.145.0`, experimental voice behavior, exact privacy boundary, configuration caveats, and release/manual checks.
- `docs/live-voice-release-checklist.md` — exact-runtime, device, lifecycle, privacy, and leak release gates.

---

### Task 1: Exact Codex version gate and launch selection

**Files:**
- Create: `DesktopPet/Bridge/CodexLaunchPolicy.swift`
- Create: `DesktopPetTests/CodexLaunchPolicyTests.swift`
- Modify: `DesktopPet/Bridge/RPCTransport.swift`
- Modify: `DesktopPet/Bridge/ProcessRPCTransport.swift`
- Modify: `DesktopPetTests/CodexAppServerTests.swift`
- Modify: `DesktopPetTests/ProcessTransportSupportTests.swift`

**Interfaces:**

```swift
enum CodexVersionPreflight: Equatable, Sendable {
    case verified
    case unsupported(version: String?)
    case unavailable
}

enum CodexLaunchMode: Equatable, Sendable {
    case textOnly
    case realtimeV3
}

struct RPCTransportStartInfo: Equatable, Sendable {
    let launchMode: CodexLaunchMode
    let preflight: CodexVersionPreflight
}

enum CodexVersionPolicy {
    static let verifiedVersion = "0.145.0"
    static let maximumEnvelopeBytes = 1024
    static func preflightVersion(in value: String) -> String?
    static func userAgentVersion(in value: String) -> String?
    static func isExactVerifiedRelease(_ value: String?) -> Bool
}

struct CodexLaunchSelection: Equatable, Sendable {
    let arguments: [String]
    let environment: [String: String]
    let startInfo: RPCTransportStartInfo
}

enum CodexLaunchPolicy {
    static func select(
        preflight: CodexVersionPreflight,
        environment: [String: String]
    ) -> CodexLaunchSelection
}

enum CodexVersionProbe {
    static func run(
        executableURL: URL,
        environment: [String: String],
        timeout: Duration = .seconds(5)
    ) async throws -> CodexVersionPreflight
}
```

Change the transport contract to:

```swift
protocol RPCTransport: Sendable {
    func start(
        eventHandler: @escaping @Sendable (RPCTransportEvent) async -> Void
    ) async throws -> RPCTransportStartInfo
    func send(_ data: Data) async throws
    func stop() async
}
```

Inject this test seam into `ProcessRPCTransport`:

```swift
typealias CodexVersionProbing = @Sendable (
    URL,
    [String: String]
) async throws -> CodexVersionPreflight
```

- [ ] **Step 1: Add failing pure version and launch-policy tests**

Create `CodexLaunchPolicyTests.swift` with exact stable-token cases:

```swift
func testAnchoredVersionParsersPreserveSuffixesWithoutScanningArbitraryText() {
    XCTAssertEqual(
        CodexVersionPolicy.preflightVersion(in: "codex-cli 0.145.0\n"),
        "0.145.0"
    )
    XCTAssertEqual(
        CodexVersionPolicy.userAgentVersion(
            in: "codex-app-server/0.145.0-alpha.1"
        ),
        "0.145.0-alpha.1"
    )
    XCTAssertEqual(
        CodexVersionPolicy.userAgentVersion(
            in: "codex-app-server/0.145.0+local"
        ),
        "0.145.0+local"
    )
    XCTAssertNil(
        CodexVersionPolicy.preflightVersion(
            in: "warning 0.145.0\ncodex-cli 0.144.4"
        )
    )
    XCTAssertNil(CodexVersionPolicy.userAgentVersion(in: "prefix 0.145.0 suffix"))
    XCTAssertNil(
        CodexVersionPolicy.userAgentVersion(
            in: "codex-app-server/0.145.0+" + String(repeating: "a", count: 1_024)
        )
    )
}

func testOnlyExactStableVerifiedReleasePassesVoiceGate() {
    for rejected in [
        nil, "0.144.4", "0.146.0", "0.145.0-alpha",
        "0.145.0-dev", "0.145.0+local",
    ] {
        XCTAssertFalse(CodexVersionPolicy.isExactVerifiedRelease(rejected))
    }
    XCTAssertTrue(CodexVersionPolicy.isExactVerifiedRelease("0.145.0"))
}

func testVerifiedPreflightSelectsFlagBeforeSubcommandAndWarnLogFilter() {
    let selection = CodexLaunchPolicy.select(
        preflight: .verified,
        environment: ["PATH": "/bin", "RUST_LOG": "trace"]
    )
    XCTAssertEqual(
        selection.arguments,
        ["--enable", "realtime_conversation", "app-server", "--stdio"]
    )
    XCTAssertEqual(selection.environment["RUST_LOG"], "warn")
    XCTAssertEqual(selection.startInfo.launchMode, .realtimeV3)
}

func testEveryNonverifiedPreflightPreservesTextLaunchAndEnvironment() {
    for result in [
        CodexVersionPreflight.unsupported(version: "0.144.4"),
        .unsupported(version: nil),
        .unavailable,
    ] {
        let selection = CodexLaunchPolicy.select(
            preflight: result,
            environment: ["RUST_LOG": "debug"]
        )
        XCTAssertEqual(selection.arguments, ["app-server", "--stdio"])
        XCTAssertEqual(selection.environment["RUST_LOG"], "debug")
        XCTAssertEqual(selection.startInfo.launchMode, .textOnly)
    }
}
```

- [ ] **Step 2: Run the focused tests and verify the new boundary is absent**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexLaunchPolicyTests
```

Expected: FAIL because `CodexLaunchPolicy` and its values do not exist.

- [ ] **Step 3: Implement anchored, bounded parsing and pure launch selection**

Reject either complete input above 1 KiB before parsing. `preflightVersion(in:)`
accepts only the complete trimmed envelope:

```text
codex-cli <major>.<minor>.<patch>[-prerelease|+build]
```

`userAgentVersion(in:)` accepts only a bounded complete product/version
envelope whose product is 1–128 ASCII letters, digits, `.`, `_`, or `-`, whose
separator is `/`, and whose optional trailing platform comment is at most 512
non-newline bytes. Neither parser scans arbitrary text for a version substring.
Both return the full version token, including a prerelease/build suffix.

`isExactVerifiedRelease` is a direct string equality check.
`CodexVersionPreflight.verified` carries no associated value, so a caller
cannot accidentally mark another version verified. `CodexLaunchPolicy.select`
must create exactly the argument/environment values asserted above and must
not mutate the input environment for text-only launch.

`CodexVersionProbe.run` must call:

```swift
let output = try await Subprocess.run(
    executableURL: executableURL,
    arguments: ["--version"],
    environment: environment,
    timeout: timeout
)
```

Return `.unavailable` on nonzero status or a non-cancellation execution error,
`.unsupported(version: nil)` for malformed UTF-8/output, `.verified` only for
exact `0.145.0`, and `.unsupported(version:)` for every other parsed token.
Rethrow `CancellationError`; a cancelled preflight must never silently select a
text fallback. Do not print or retain raw stdout/stderr. Make the probe timeout
an injected argument defaulting to five seconds so timeout tests do not wait on
wall clock.

- [ ] **Step 4: Propagate launch metadata through the transport**

Change `ProcessRPCTransport.start` in this order:

1. Atomically move transport lifecycle from `idle` to `starting`; a concurrent
   second start throws `alreadyRunning` even though `process` is still nil.
2. Validate executable and working directory.
3. Resolve the login-shell environment once.
4. Check cancellation and generation.
5. Run the injected version probe.
6. Check cancellation and generation again.
7. Select launch arguments/environment.
8. Configure and run the child, then move lifecycle to `running`.
9. Start readers.
10. Return `selection.startInfo`.

Every thrown/cancelled path restores `idle` only for its own generation.

Its initializer becomes:

```swift
init(
    executableURL: URL,
    workingDirectoryURL: URL,
    maxStderrBytes: Int = 64 * 1024,
    environmentProvider: @escaping @Sendable () async throws -> [String: String] = {
        try await LoginShellEnvironment.resolve()
    },
    versionProbe: @escaping CodexVersionProbing = { executableURL, environment in
        try await CodexVersionProbe.run(
            executableURL: executableURL,
            environment: environment
        )
    },
    postRunInitialization: @escaping @Sendable () throws -> Void = {}
)
```

Update every fake transport to return an injected `RPCTransportStartInfo`, defaulting to:

```swift
RPCTransportStartInfo(
    launchMode: .textOnly,
    preflight: .unsupported(version: "test")
)
```

- [ ] **Step 5: Add process-level argument, fallback, and environment tests**

Extend `ProcessTransportSupportTests.swift` with a temporary executable fixture that records its received arguments and selected environment to its stdout JSONL stream. Inject the probe so no test invokes the machine's Codex binary. Cover:

- `.verified` launches with the feature flag before `app-server`;
- `.unsupported("0.144.4")`, `.unsupported(nil)`, and `.unavailable` launch unflagged;
- voice launch changes inherited `RUST_LOG=trace` to `warn`;
- text launch preserves `RUST_LOG=trace`;
- cancellation after environment resolution prevents child launch;
- cancellation during the probe cannot fall back to an unflagged child;
- `stop()` during environment/preflight invalidates `starting` and prevents
  child launch;
- concurrent starts during environment/probe resolution permit only one launch;
- `start` returns the exact selected metadata.

Also test `CodexVersionProbe.run` itself with tiny executable fixtures for exact
stable output, prerelease/build output, malformed output, nonzero status,
bounded timeout, and cancellation.

- [ ] **Step 6: Run the launch and existing transport suites**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexLaunchPolicyTests \
  -only-testing:DesktopPetTests/ProcessTransportSupportTests \
  -only-testing:DesktopPetTests/CodexAppServerTests
```

Expected: PASS with no live Codex dependency.

- [ ] **Step 7: Commit the version-gated launch**

```bash
git add DesktopPet/Bridge/CodexLaunchPolicy.swift \
  DesktopPet/Bridge/RPCTransport.swift \
  DesktopPet/Bridge/ProcessRPCTransport.swift \
  DesktopPetTests/CodexAppServerTests.swift \
  DesktopPetTests/CodexLaunchPolicyTests.swift \
  DesktopPetTests/ProcessTransportSupportTests.swift
git commit -m "feat: gate realtime Codex launch by exact version"
```

---

### Task 2: Bounded typed realtime notification mapping

**Files:**
- Create: `DesktopPet/Protocol/CodexRealtimeModels.swift`
- Create: `DesktopPetTests/CodexRealtimeMapperTests.swift`
- Modify: `DesktopPet/Protocol/CodexModels.swift`
- Modify: `DesktopPet/Bridge/CodexAppServer.swift`
- Modify: `DesktopPet/Session/PetSession.swift`
- Modify: `DesktopPetTests/CodexEventMapperTests.swift`
- Modify: `DesktopPetTests/CodexAppServerTests.swift`

**Interfaces:**

```swift
enum RealtimeLimits {
    static let sdpBytes = 256 * 1024
    static let captionBytes = 32 * 1024
    static let errorBytes = 8 * 1024
    static let closeReasonBytes = 1024
    static let sessionIDBytes = 1024
    static let roleBytes = 64
    static let scriptMessageBytes = 272 * 1024

    static func isWithin(_ value: String, byteLimit: Int) -> Bool
    static func utf8Prefix(_ value: String, byteLimit: Int) -> String
    static func sanitizedDisplayText(
        _ value: String,
        byteLimit: Int,
        truncationMarker: String
    ) -> BoundedRealtimeText
}

struct BoundedRealtimeText: Equatable, Sendable {
    let value: String
    let wasTruncated: Bool
}

enum RealtimeConversationVersion: Equatable, Sendable {
    case v3
    case unsupported(String)
}

enum RealtimeTranscriptRole: Equatable, Sendable {
    case user
    case assistant
}

enum RealtimeCloseReason: Equatable, Sendable {
    case requested
    case transportClosed
    case error
    case other(String?)
}

enum CodexRealtimeEvent: Equatable, Sendable {
    case started(
        threadID: String,
        sessionID: String?,
        version: RealtimeConversationVersion
    )
    case transcriptDelta(
        threadID: String,
        role: RealtimeTranscriptRole,
        delta: BoundedRealtimeText
    )
    case transcriptDone(
        threadID: String,
        role: RealtimeTranscriptRole,
        text: BoundedRealtimeText
    )
    case sdp(threadID: String, value: String)
    case error(threadID: String, message: BoundedRealtimeText)
    case closed(threadID: String, reason: RealtimeCloseReason)
}

enum CodexEventMappingOutcome: Equatable, Sendable {
    case event(CodexEvent)
    case ignored
    case realtimeInvalid(threadID: String?, message: String)
}
```

Add to `CodexEvent`:

```swift
case realtime(CodexRealtimeEvent)
case realtimeProtocolError(threadID: String?, message: String)
```

Change the mapper signature to:

```swift
static func map(
    method: String,
    params: JSONValue
) throws -> CodexEventMappingOutcome
```

- [ ] **Step 1: Write valid-event and ignore-path tests**

Create `CodexRealtimeMapperTests.swift` with one exact fixture for each mapped method:

```swift
XCTAssertEqual(
    try CodexEventMapper.map(
        method: "thread/realtime/started",
        params: .object([
            "threadId": .string("thread-1"),
            "realtimeSessionId": .string("thread-1"),
            "version": .string("v3"),
        ])
    ),
    .event(.realtime(.started(
        threadID: "thread-1",
        sessionID: "thread-1",
        version: .v3
    )))
)
```

Add equivalent exact assertions for:

- `realtimeSessionId: null`;
- V1, V2, and future version values mapping to `.unsupported(raw)`;
- user/assistant transcript delta;
- user/assistant transcript done;
- SDP;
- sanitized/truncated error;
- `requested`, `transport_closed`, `error`, null, and future close reasons.

Assert `.ignored` for:

```swift
"thread/realtime/itemAdded"
"thread/realtime/outputAudio/delta"
"thread/realtime/futureEvent"
```

and for bounded but unknown transcript roles. Raw `itemAdded` content must not appear in any returned value.

- [ ] **Step 2: Write malformed-event and boundary tests**

Table-drive missing, null, wrong-type, and oversized required fields. Recognized methods must return `.realtimeInvalid` and must not throw. Include:

- missing or nonstring `threadId`;
- missing/wrong `version`;
- nonstring/non-null session ID and session ID over 1 KiB;
- role over 64 bytes;
- missing/wrong transcript `delta`/`text`;
- SDP over 256 KiB;
- missing/wrong error message;
- nonstring/non-null close reason.

Verify UTF-8 truncation with multi-byte scalars:

```swift
let bounded = RealtimeLimits.sanitizedDisplayText(
    String(repeating: "🙂", count: 3),
    byteLimit: 9,
    truncationMarker: "…"
)
XCTAssertEqual(bounded.value, "🙂…")
XCTAssertTrue(bounded.wasTruncated)
XCTAssertLessThanOrEqual(bounded.value.utf8.count, 9)
XCTAssertNotNil(bounded.value.data(using: .utf8))
```

Verify user-visible errors, close reasons, and transcript text remove C0/C1
control characters except `\n`, `\r`, and `\t`, plus bidi-control scalars
U+061C, U+200E–U+200F, U+202A–U+202E, and U+2066–U+2069. Preserve ordinary
Unicode, emoji variation selectors, and zero-width joiners. SDP is not
display-sanitized; it is rejected if oversized. Caption accumulation applies
its own cumulative bound again in Task 8.

- [ ] **Step 3: Run mapper tests and verify the old optional/throwing API fails**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexRealtimeMapperTests \
  -only-testing:DesktopPetTests/CodexEventMapperTests
```

Expected: FAIL because realtime models and mapping outcomes do not exist.

- [ ] **Step 4: Implement the limits and realtime mapper**

Keep the existing ordinary switch logic throwing exactly as it does today. Route `method.hasPrefix("thread/realtime/")` through a private nonthrowing function. That function catches its own validation errors and returns:

```swift
.realtimeInvalid(
    threadID: params["threadId"]?.stringValue,
    message: RealtimeLimits.sanitizedDisplayText(
        "Notification '\(method)' has invalid parameters: \(detail).",
        byteLimit: RealtimeLimits.errorBytes,
        truncationMarker: "…"
    ).value
)
```

Unknown realtime method/role and the two intentionally unused methods return `.ignored`. Do not log or pretty-print their params. For close reasons, preserve only the bounded sanitized value in `.other`; for known values use fixed enum cases.

Map every transcript delta/done through `sanitizedDisplayText` with the 32 KiB
caption limit before publishing it. Preserve `wasTruncated` in the typed event.
Task 8 applies the same 32 KiB limit cumulatively per role, so many individually
valid deltas cannot grow memory without bound. SDP is rejected rather than
truncated.

Wrap every ordinary mapped event as `.event(event)` and ordinary unknown methods as `.ignored`.

- [ ] **Step 5: Update app-server routing without weakening ordinary validation**

In `CodexAppServer.handle(.notification)`:

```swift
switch try CodexEventMapper.map(method: method, params: params) {
case let .event(event):
    await publish(event)
case .ignored:
    break
case let .realtimeInvalid(threadID, message):
    await publish(.realtimeProtocolError(threadID: threadID, message: message))
}
```

The surrounding `do/catch` continues to shut down for thrown ordinary mapping errors. Add an app-server test that sends malformed realtime SDP, receives `.realtimeProtocolError`, then successfully sends `model/list` over the same connection. Keep the existing malformed ordinary-notification test and assert it still publishes `.disconnected`.

- [ ] **Step 6: Update exhaustive event switches and run protocol tests**

Update existing test comparisons and every exhaustive `CodexEvent` switch with
the two new cases. At this task boundary, session routing may ignore them
explicitly; Task 10 will connect the coordinator.

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexRealtimeMapperTests \
  -only-testing:DesktopPetTests/CodexEventMapperTests \
  -only-testing:DesktopPetTests/CodexAppServerTests
```

Expected: PASS; malformed realtime input leaves text requests usable.

- [ ] **Step 7: Commit bounded realtime mapping**

```bash
git add DesktopPet/Protocol/CodexRealtimeModels.swift \
  DesktopPet/Protocol/CodexModels.swift \
  DesktopPet/Bridge/CodexAppServer.swift \
  DesktopPet/Session/PetSession.swift \
  DesktopPetTests/CodexRealtimeMapperTests.swift \
  DesktopPetTests/CodexEventMapperTests.swift \
  DesktopPetTests/CodexAppServerTests.swift
git commit -m "feat: map bounded Codex realtime events"
```

---

### Task 3: Minimal realtime request shapes and launch-authoritative availability

**Files:**
- Create: `DesktopPet/Voice/LiveVoiceModels.swift`
- Modify: `DesktopPet/Protocol/CodexRequestFactory.swift`
- Modify: `DesktopPet/Protocol/CodexModels.swift`
- Modify: `DesktopPet/Protocol/CodexRealtimeModels.swift`
- Modify: `DesktopPet/Bridge/CodexAppServer.swift`
- Modify: `DesktopPetTests/CodexRequestFactoryTests.swift`
- Modify: `DesktopPetTests/CodexAppServerTests.swift`
- Modify: `DesktopPetTests/PetSessionTests.swift`
- Modify: `DesktopPetTests/ConversationPanelTests.swift`
- Modify: `DesktopPetTests/PetPanelLayoutTests.swift`

**Interfaces:**

```swift
enum LiveVoiceAvailability: Equatable, Sendable {
    case available
    case unavailable(VoiceUnavailableReason)
}

enum VoiceUnavailableReason: Equatable, Sendable {
    case notConnected
    case unsupportedCodexVersion(expected: String, detected: String)
    case versionCheckUnavailable(expected: String)
    case launchVersionDisagreement(
        expected: String,
        preflight: String,
        initialized: String
    )

    var message: String { get }
}

enum RealtimeRequestError: Error, Equatable, LocalizedError, Sendable {
    case unavailable
    case offerSDPTooLarge(maximumBytes: Int)
    case invalidStartResponse
}
```

`VoiceUnavailableReason.message` uses these exact bounded strings:

```swift
case .notConnected:
    "Connect to Codex to use Live Voice."
case let .unsupportedCodexVersion(expected, detected):
    "Live Voice requires Codex \(expected); detected \(detected)."
case let .versionCheckUnavailable(expected):
    "Live Voice requires a successful Codex \(expected) version check. Text mode is still available."
case let .launchVersionDisagreement(expected, preflight, initialized):
    "Live Voice is disabled because Codex version checks disagreed (expected \(expected), preflight \(preflight), initialized \(initialized))."
```

The version envelope cap from Task 1 bounds every interpolated value.

Extend:

```swift
struct ConnectionInfo: Equatable, Sendable {
    let codexVersion: String
    let codexHome: String?
    let userAgent: String?
    let warning: String?
    let liveVoiceAvailability: LiveVoiceAvailability
}
```

Request factory signatures:

```swift
static func initializeParams(realtimeEnabled: Bool) -> JSONValue
static func startRealtimeParams(
    threadID: String,
    offerSDP: String
) throws -> JSONValue
static func stopRealtimeParams(threadID: String) -> JSONValue
```

- [ ] **Step 1: Replace the initialize test with exact text and voice shapes**

Assert text-only initialization remains:

```swift
.object([
    "clientInfo": .object([
        "name": .string("macos_pet"),
        "title": .string("macOS Pet"),
        "version": .string("0.1.0"),
    ]),
    "capabilities": .object([
        "mcpServerOpenaiFormElicitation": .bool(true),
    ]),
])
```

Assert voice initialization is exactly:

```swift
.object([
    "clientInfo": .object([
        "name": .string("macos_pet"),
        "title": .string("macOS Pet"),
        "version": .string("0.1.0"),
    ]),
    "capabilities": .object([
        "experimentalApi": .bool(true),
        "mcpServerOpenaiFormElicitation": .bool(true),
        "optOutNotificationMethods": .array([
            .string("thread/realtime/outputAudio/delta"),
        ]),
    ]),
])
```

Assert there is no attestation or other field.

- [ ] **Step 2: Add failing minimal start/stop request tests**

The start assertion is:

```swift
XCTAssertEqual(
    try CodexRequestFactory.startRealtimeParams(
        threadID: "thread-1",
        offerSDP: "v=0\r\n"
    ),
    .object([
        "threadId": .string("thread-1"),
        "version": .string("v3"),
        "outputModality": .string("audio"),
        "transport": .object([
            "type": .string("webrtc"),
            "sdp": .string("v=0\r\n"),
        ]),
    ])
)
```

Assert each of these exact optional keys is nil:

```swift
[
    "model",
    "prompt",
    "realtimeSessionId",
    "voice",
    "includeStartupContext",
    "initialItems",
    "clientManagedHandoffs",
    "flushTranscriptTailOnSessionEnd",
    "codexResponsesAsItems",
    "codexResponseItemPrefix",
    "codexResponseHandoffMode",
]
```

Also assert no append text/audio/speech method is added. Assert an SDP of
exactly 256 KiB passes and 256 KiB + 1 byte throws
`RealtimeRequestError.offerSDPTooLarge(maximumBytes: 262_144)` without
embedding SDP in the error.

Assert stop params equal only `.object(["threadId": .string("thread-1")])`.

- [ ] **Step 3: Run request tests and verify failure**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexRequestFactoryTests
```

Expected: FAIL against the old constant initialize params and absent realtime methods.

- [ ] **Step 4: Implement the exact request factory**

Implement only the three signatures above. Do not add append-text/audio/speech, voice-listing, model, prompt, or policy helpers.

- [ ] **Step 5: Make connection availability depend on both launch and initialize**

Capture `let startInfo = try await transport.start(...)` before `initialize`. Select `initializeParams(realtimeEnabled: startInfo.launchMode == .realtimeV3)`.

Parse the initialized user-agent with
`CodexVersionPolicy.userAgentVersion(in:)`, preserving suffixes. Compute
availability as:

| Launch/preflight | Initialized | Availability |
|---|---|---|
| verified `0.145.0`, realtime V3 | exact `0.145.0` | `.available` |
| unsupported parsed version, text-only | any | `.unsupportedCodexVersion` |
| unavailable/unparseable preflight, text-only | any | `.versionCheckUnavailable` |
| verified `0.145.0`, realtime V3 | missing, different, or suffixed | `.launchVersionDisagreement` |

The existing compatibility `warning` remains nonfatal and moves its verified
constant to `CodexVersionPolicy.verifiedVersion`. Produce a warning for every
launch/initialize disagreement, including an unavailable or malformed
preflight followed by an exact initialized `0.145.0`. Never mark voice
available solely from the initialized user-agent when the process was launched
text-only.

- [ ] **Step 6: Test all handshake combinations**

Make `TestRPCTransport` accept `startInfo`. Assert:

- exact voice launch sends voice initialize params and returns `.available`;
- exact initialized version after text-only preflight remains unavailable;
- `0.145.0-alpha`, `0.145.0-dev`, and `0.145.0+local` initialized user agents remain unavailable;
- verified preflight plus initialized mismatch keeps the text connection usable with warning and disagreement reason;
- failed/unparseable preflight sends text-only capabilities;
- failed or unparseable preflight followed by an exact initialized `0.145.0`
  still emits the required launch/initialize disagreement warning and remains
  voice-unavailable;
- raw detected version is preserved in `ConnectionInfo.codexVersion`.

Update every test fixture constructor with an explicit `liveVoiceAvailability`, normally `.unavailable(.unsupportedCodexVersion(expected: "0.145.0", detected: "test"))`.

- [ ] **Step 7: Run request and connection suites**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexRequestFactoryTests \
  -only-testing:DesktopPetTests/CodexAppServerTests
```

Expected: PASS for voice and text handshake matrices.

- [ ] **Step 8: Commit protocol requests and availability**

```bash
git add DesktopPet/Protocol/CodexRequestFactory.swift \
  DesktopPet/Protocol/CodexModels.swift \
  DesktopPet/Protocol/CodexRealtimeModels.swift \
  DesktopPet/Voice/LiveVoiceModels.swift \
  DesktopPet/Bridge/CodexAppServer.swift \
  DesktopPetTests/CodexRequestFactoryTests.swift \
  DesktopPetTests/CodexAppServerTests.swift \
  DesktopPetTests/PetSessionTests.swift \
  DesktopPetTests/ConversationPanelTests.swift \
  DesktopPetTests/PetPanelLayoutTests.swift
git commit -m "feat: add minimal V3 realtime requests"
```

---

### Task 4: Request-local realtime RPC timeout and cancellation

**Files:**
- Modify: `DesktopPet/Bridge/CodexAppServer.swift`
- Modify: `DesktopPet/Session/PetSession.swift`
- Modify: `DesktopPetTests/CodexAppServerTests.swift`
- Modify: `DesktopPetTests/ConversationPanelTests.swift`
- Modify: `DesktopPetTests/PetPanelLayoutTests.swift`
- Modify: `DesktopPetTests/PetSessionTests.swift`

**Interfaces:**

Add to `CodexServing` and `CodexAppServer`:

```swift
func startRealtime(threadID: String, offerSDP: String) async throws
func stopRealtime(threadID: String) async throws
```

Internal app-server policy:

```swift
private enum RequestTimeoutPolicy: Sendable {
    case disconnect
    case requestOnly
}

private struct PendingRequest {
    let result: RequestResult
    let timeoutTask: Task<Void, Never>
    let timeoutPolicy: RequestTimeoutPolicy
}

private actor RequestResult {
    func wait() async throws -> JSONValue
    func resolve(_ result: Result<JSONValue, any Error>)
}

private actor WriteResult {
    func wait() async throws
    func resolve(_ result: Result<Void, any Error>)
}

private struct QueuedWrite: Sendable {
    let writerGeneration: UInt64
    let requestID: RPCID?
    let data: Data
    let completion: WriteResult?
}

private var writerGeneration: UInt64
private var nextWriterID: UInt64
private var activeWriterID: UInt64?
private var writeDrainTask: Task<Void, Never>?

private func request(
    method: String,
    params: JSONValue,
    timeoutPolicy: RequestTimeoutPolicy = .disconnect
) async throws -> JSONValue

private func enqueueWrite(_ write: QueuedWrite)
private func ensureWriteDrain()
private func drainWrites(
    generation: UInt64,
    writerID: UInt64
) async
```

- [ ] **Step 1: Add failing request-shape and success tests**

In `CodexAppServerTests`, complete an exact `0.145.0` voice handshake, invoke `startRealtime`, decode outgoing JSONL, and assert method/params exactly match Task 3. Reply with `{}` and assert success; then do the same for `stopRealtime`.

For start, assert only exact `.object([:])` is accepted. A nonobject or nonempty response
throws `RealtimeRequestError.invalidStartResponse` without disconnecting text.
An exact `{}` still is not a lifecycle signal; lifecycle truth remains the
notifications plus peer state.

- [ ] **Step 2: Add timeout and cancellation isolation tests**

Use a 20 ms injected request timeout:

1. Start a realtime request and do not reply.
2. Assert it throws `.requestTimedOut("thread/realtime/start")`.
3. Send and complete `model/list` over the same transport.
4. Assert no `.disconnected` event was published.

Repeat for stop. Add cancellation cases that cancel start/stop, deliver a late response to the removed request ID, then complete a normal request. Keep the existing ordinary request-timeout test and assert it still stops the transport and publishes `.disconnected`.

After each realtime cancellation, advance beyond the original injected timeout
and assert no delayed timeout changes connection state. Add a transport whose
`send` can be suspended: the realtime caller must still time out/cancel while
the single writer remains stalled, and disconnecting the transport must settle
the owned writer task.

Add two writer-lifecycle regressions:

- let the queue drain completely, then enqueue another ordinary request and
  prove a fresh worker sends it rather than leaving it stranded behind a
  completed-but-nonnil task handle;
- stall an old-generation send, disconnect, reconnect the same fake transport,
  and prove shutdown awaits the old worker before the new generation starts;
  only the new initialize and later request are written, in order, with no old
  queued bytes consumed or cleared by the resumed worker.

With text-only availability, call `startRealtime` and assert
`RealtimeRequestError.unavailable` is thrown before allocating an ID or
enqueuing any realtime write.

Add an ordering test that starts realtime, stalls its response, immediately
submits stop, and asserts outgoing methods are observed in this order:

```swift
[
    "thread/realtime/start",
    "thread/realtime/stop",
]
```

- [ ] **Step 3: Run focused app-server tests and verify failure**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexAppServerTests
```

Expected: FAIL because realtime methods and timeout policy do not exist.

- [ ] **Step 4: Implement the narrow policy distinction**

`startRealtime` calls `requireConnection`, additionally guards the
connection's computed `LiveVoiceAvailability == .available`, uses the request
factory, and passes `.requestOnly`. Reset this internal availability gate
during every shutdown/reconnect path. `stopRealtime` remains available for
cleanup after voice launch was enabled even if the coordinator is already
failing.

Replace per-request unstructured send tasks with one app-server-owned FIFO and
one drain task. `request` performs these actor-isolated steps before its first
suspension:

1. allocate the ID and buffering `RequestResult`;
2. store `PendingRequest` and start its timeout;
3. append one current-generation
   `QueuedWrite(writerGeneration:requestID:data:completion:)`;
4. call `ensureWriteDrain`;
5. only then await `RequestResult.wait()`.

`drainWrites` removes one entry at a time and awaits
`transport.send(entry.data)` before taking the next. A request write failure
resolves/removes that request; a notification/server-response write uses its
optional `WriteResult` so its caller can await actual delivery. Route
`initialized`, server-request responses, and all requests through the same
queue; there is one JSONL writer and no competing direct send.

Each connection owns a monotonically increasing `writerGeneration`; each drain
gets a separate `writerID`. Before dequeuing and after every await, the worker
must match both current identities. When it observes an empty queue, it
atomically clears `activeWriterID` and `writeDrainTask` only if it still owns
them, then rechecks and starts a successor if actor-isolated queue state is
nonempty. Because enqueue and worker exit mutate these fields on the same actor
without an intervening suspension, an enqueue either joins the live worker or
starts its successor—there is no completed-but-nonnil window.
`connect` begins a fresh generation only after the preceding shutdown worker
has settled and before enqueueing `initialize`.

This preserves enqueue order even when a transport write stalls, while
request timeout/cancellation can still resolve its independent
`RequestResult`. `timeOutRequest` removes/resolves the matching pending request
in both policies, then calls `shutDown` only for `.disconnect`. Make
`finishRequest` async so it can resolve `RequestResult`; await it from response,
failure, timeout, send-error, cancellation, and shutdown paths.

Shutdown first increments `writerGeneration`, detaches and cancels the exact
old worker handle, and fails/removes only old-generation queued receipts and
pending requests. It then stops the transport to release a blocked
process-input write and awaits that captured worker before permitting
reconnect. A stale worker checks generation/identity after resuming and cannot
dequeue, resolve, clear, or restart the new generation's queue.

Cancellation continues to remove/resume only its request. A late response for an unknown ID remains ignored by `finishRequest`.

The coordinator marks start conservatively as possibly sent before invoking
`startRealtime`; cancelling a waiter does not prove the transport write was
prevented, so teardown retains the remote barrier through its deadline.

- [ ] **Step 5: Add service methods to test fakes without changing normal turn ownership**

Extend `FakeCodexService` in `PetSessionTests.swift` with recorded realtime
calls and injectable continuations/errors. Add inert throwing realtime stubs to
`ConversationPanelTestService` and `PanelTestService`; those conformers cannot
exercise voice yet. Do not use these methods from `PetSession` in this task.
This keeps the complete test target compiling while Task 7 introduces the
coordinator.

- [ ] **Step 6: Run bridge and session suites**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CodexAppServerTests \
  -only-testing:DesktopPetTests/ConversationPanelTests \
  -only-testing:DesktopPetTests/PetPanelLayoutTests \
  -only-testing:DesktopPetTests/PetSessionTests
```

Expected: PASS; ordinary timeout remains fatal, realtime timeout/cancel does not disconnect text.

- [ ] **Step 7: Commit request-local realtime RPCs**

```bash
git add DesktopPet/Bridge/CodexAppServer.swift \
  DesktopPet/Session/PetSession.swift \
  DesktopPetTests/CodexAppServerTests.swift \
  DesktopPetTests/ConversationPanelTests.swift \
  DesktopPetTests/PetPanelLayoutTests.swift \
  DesktopPetTests/PetSessionTests.swift
git commit -m "feat: isolate realtime request failures"
```

---

### Task 5: Adapter-driven browser WebRTC runtime

**Files:**
- Create: `VoiceResources/Voice/voice.html`
- Create: `VoiceResources/Voice/voice-runtime.mjs`
- Create: `VoiceResources/Voice/voice-page.mjs`
- Modify: `DesktopPet.xcodeproj/project.pbxproj`
- Create: `VoiceTests/voice-runtime.test.mjs`

**Interfaces:**

`voice-runtime.mjs` exports one constructor:

```javascript
export function createVoiceRuntime({ adapter, emit }) {
  // The named functions below close over this runtime's single active record.
  return Object.freeze({ start, applyAnswer, setMuted, stopMedia, closeTransport });
}
```

The injected adapter has exactly:

```javascript
{
  getUserMedia(constraints),
  createPeerConnection(),
  createMediaStream(tracks),
  audioElement,
}
```

The runtime emits only these bounded control messages:

```javascript
{ generation: "1", type: "captureStarted" }
{ generation: "1", type: "peerState", state: "connecting" }
{ generation: "1", type: "peerState", state: "connected" }
{ generation: "1", type: "peerState", state: "disconnected" }
{ generation: "1", type: "peerState", state: "failed" }
{ generation: "1", type: "peerState", state: "closed" }
{ generation: "1", type: "captureStopped" }
{ generation: "1", type: "failure", operation: "media", message: "Media operation failed." }
```

Generation crosses JavaScript as a canonical unsigned-decimal string, not a JavaScript number.

- [ ] **Step 1: Write Node tests against faked browser primitives**

Create a fake stream, track, data channel, peer, and audio element. The suite must include these named tests:

```javascript
import { createVoiceRuntime } from "../VoiceResources/Voice/voice-runtime.mjs";
```

```javascript
test("start captures audio, adds its track, creates oai-events, and returns ICE-complete SDP")
test("generation validation accepts only canonical UInt64 decimal strings")
test("stale getUserMedia resolution stops every returned track")
test("applyAnswer installs one structured remote description for the current generation")
test("mute toggles MediaStreamTrack.enabled at the source")
test("remote audio is attached and remote video is stopped")
test("missing or ended local audio track fails before captureStarted")
test("local audio track ending emits one media failure")
test("oai-events messages are discarded without emitting or retaining payloads")
test("oversized and flooded oai-events messages remain unbuffered")
test("peer states are generation-bound")
test("stopMedia releases capture and playback but retains channel and peer")
test("a remote track arriving after stopMedia is stopped without playback")
test("closeTransport is idempotent and closes channel and peer")
test("stopMedia settles pending permission, offer, ICE, and answer operations")
test("every failed start path releases acquired media")
```

The first test must assert:

```javascript
assert.deepEqual(adapter.constraints, [{ audio: true }]);
assert.equal(peer.addedTracks[0].track.kind, "audio");
assert.equal(peer.createdChannels[0].label, "oai-events");
assert.equal(peer.localDescription.sdp, "offer-complete");
assert.deepEqual(await runtime.start("7"), { sdp: "offer-complete" });
```

The stale capture test calls `stopMedia("7")` while `getUserMedia` is pending,
asserts the native-facing start promise rejects immediately, resolves the
browser promise later, and asserts `track.stopCalls === 1` and that no
`captureStarted` message was emitted.

- [ ] **Step 2: Run the JavaScript suite and verify missing-module failure**

Run:

```bash
node --test VoiceTests/voice-runtime.test.mjs
```

Expected: FAIL because `voice-runtime.mjs` does not exist.

- [ ] **Step 3: Implement the generation-bound runtime**

Use one closure-owned record:

```javascript
let active = null;

function isCurrent(generation) {
  return active !== null && active.generation === generation;
}

function mayUseMedia(generation) {
  return isCurrent(generation) && !active.mediaStopped;
}
```

`start(generation)` must:

1. Reject a noncanonical generation, a decimal value above `UInt64.max`, or an
   overlapping `active` record; compare generations as strings after this
   validation and never coerce them through JavaScript `Number`.
2. Install an active record with `mediaStopped: false` and a cancellation
   promise before awaiting permission.
3. Await `getUserMedia({ audio: true })`.
4. If stale, disable and stop every returned track and return a rejected `AbortError`.
5. Stop every unexpected non-audio local track immediately, require at least
   one live audio track, retain it, attach one ended handler, emit
   `captureStarted`, and create the peer.
6. Add each local audio track.
7. Create exactly one `oai-events` data channel before `createOffer`.
8. Assign a no-op `message` handler that does not parse, emit, log, or append event data.
9. Install track and connection-state handlers.
10. Create/set the local offer.
11. Await `peer.iceGatheringState === "complete"` through
    `icegatheringstatechange`; reject `iceConnectionState === "failed"` or peer
    failure and let native's 20-second deadline handle a hang.
12. Return only `{ sdp: peer.localDescription.sdp }`.

Race every permission/offer/ICE/answer await against the active record's
cancellation promise. At every await boundary, stale generation cleanup must
run before returning. Cancelling settles the runtime's native-facing promise
even if a browser primitive never settles, and removes every ICE/track
operation listener it installed.

`applyAnswer` accepts only a string and calls:

```javascript
await peer.setRemoteDescription({ type: "answer", sdp });
```

`setMuted` sets every local audio track's `enabled` to `!muted`.

For a remote `track` event, first check `mayUseMedia(generation)`. If media was
stopped or the generation is stale, immediately stop every track in the event
and its streams and do not assign `srcObject` or call `play`. Otherwise stop
video/non-audio tracks immediately. If the event supplies no stream, construct
an audio-only stream through `createMediaStream(tracks)`. Attach it, call
`audioElement.play()`, and convert a play rejection into a bounded
fixed-operation failure without logging.

`stopMedia` atomically sets `mediaStopped = true`, cancels pending media
operations, disables/stops local tracks,
stops retained remote media tracks, pauses playback, assigns `srcObject = null`,
and emits `captureStopped`. It deliberately retains peer connection,
connection-state handler, and `oai-events` channel for the remote close barrier.

`closeTransport` removes remaining handlers, closes the data channel, closes
the peer, clears the active record, and succeeds on repeats. No method calls
`console`, `fetch`, `getDisplayMedia`, `localStorage`, `indexedDB`,
`MediaRecorder`, or any filesystem API.

Before `emit`, enforce the 272 KiB complete-message limit in JavaScript. Failure
events use a fixed operation code and fixed operation-safe message, optionally
including only a bounded safe exception `name`; never forward
`error.message`, arguments, SDP, device labels, or raw event content. Apply the
8 KiB/control-character bound before `postMessage`, so an exception cannot send
an unbounded or sensitive value to native code.

Map `NotAllowedError` to "Microphone access was denied.",
`NotFoundError` to "No microphone is available.", and all other browser
failures to a fixed operation message such as "Voice offer creation failed."

- [ ] **Step 4: Add the strict local document and browser adapter**

`voice.html` contains only:

```html
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta http-equiv="Content-Security-Policy"
        content="default-src 'none'; script-src 'self'; media-src 'self' blob:; connect-src 'none'; img-src 'none'; style-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'">
  <title>Desktop Pet Voice Media</title>
</head>
<body>
  <audio id="remote-audio" autoplay></audio>
  <script type="module" src="voice-page.mjs"></script>
</body>
</html>
```

`voice-page.mjs` imports `createVoiceRuntime`, binds the real browser adapter, and publishes exactly:

```javascript
globalThis.desktopPetVoice = Object.freeze({
  start: (generation) => runtime.start(generation),
  applyAnswer: (generation, sdp) => runtime.applyAnswer(generation, sdp),
  setMuted: (generation, muted) => runtime.setMuted(generation, muted),
  stopMedia: (generation) => runtime.stopMedia(generation),
  closeTransport: (generation) => runtime.closeTransport(generation),
});
```

Its `emit` calls only:

```javascript
globalThis.webkit.messageHandlers.desktopPetVoice.postMessage(message);
```

Do not send a script-originated readiness message. Native code establishes
readiness only after exact-document navigation finishes and a structured
`typeof globalThis.desktopPetVoice.start === "function"` bootstrap probe
succeeds. Do not expose thread IDs, captions, SDP, credentials, app-server
objects, or raw `oai-events` payloads to the message handler.

- [ ] **Step 5: Register one exact Voice resource folder**

Because `VoiceResources` is outside the synchronized Swift source root, add one
folder reference for `VoiceResources/Voice` to the DesktopPet target's existing
Resources phase, named `Voice`. The build must preserve this exact inventory:

```text
Contents/Resources/Voice/voice.html
Contents/Resources/Voice/voice-runtime.mjs
Contents/Resources/Voice/voice-page.mjs
```

Do not add `VoiceTests`, source maps, package metadata, or generated caches to
the resource reference.

- [ ] **Step 6: Run runtime tests twice to expose retained state**

Run:

```bash
node --test VoiceTests/voice-runtime.test.mjs
node --test VoiceTests/voice-runtime.test.mjs
```

Expected: both runs PASS with no dependency installation.

- [ ] **Step 7: Commit the browser media core**

```bash
git add VoiceResources/Voice/voice.html \
  VoiceResources/Voice/voice-runtime.mjs \
  VoiceResources/Voice/voice-page.mjs \
  DesktopPet.xcodeproj/project.pbxproj \
  VoiceTests/voice-runtime.test.mjs
git commit -m "feat: add isolated WebRTC voice runtime"
```

---

### Task 6: Hardened disposable `VoiceWebViewHost`

**Files:**
- Create: `DesktopPet/Voice/VoiceWebViewHost.swift`
- Create: `DesktopPetTests/VoiceWebViewHostTests.swift`
- Modify: `DesktopPetTests/CharacterWebViewHostTests.swift`

**Interfaces:**

```swift
enum VoicePeerState: String, Equatable, Sendable {
    case connecting
    case connected
    case disconnected
    case failed
    case closed
}

enum VoiceMediaEvent: Equatable, Sendable {
    case captureStarted(generation: UInt64)
    case peerState(generation: UInt64, state: VoicePeerState)
    case captureStopped(generation: UInt64)
    case failure(generation: UInt64, message: String)
    case contentProcessTerminated(generation: UInt64)
}

enum VoiceMediaHostError: Error, Equatable, LocalizedError, Sendable {
    case resourceUnavailable
    case pageUnavailable
    case invalidBridgeMessage
    case oversizedBridgeMessage
    case invalidOffer
    case invalidAnswer
    case staleGeneration
    case javascript(operation: String)
    case captureDidNotRelease
}

@MainActor
protocol VoiceMediaHosting: AnyObject {
    var generation: UInt64 { get }
    func requestOffer() async throws -> String
    func applyAnswer(_ sdp: String) async throws
    func setMuted(_ muted: Bool) async throws
    func stopLocalMedia() -> Task<Result<Void, VoiceMediaHostError>, Never>
    func closeTransport() -> Task<Void, Never>
    func dispose()
}

@MainActor
protocol VoiceMediaViewMounting: AnyObject {
    func mountVoiceMediaView(_ view: NSView)
    func unmountVoiceMediaView(_ view: NSView)
}

@MainActor
protocol VoiceWebViewOperating: AnyObject {
    var microphoneCaptureState: WKMediaCaptureState { get }
    func setMicrophoneCaptureState(_ state: WKMediaCaptureState) async
    func callAsyncJavaScript(
        _ body: String,
        arguments: [String: Any],
        in frame: WKFrameInfo?,
        contentWorld: WKContentWorld
    ) async throws -> Any?
}

typealias VoiceHostSleeping = @Sendable (Duration) async throws -> Void
typealias VoiceWebViewOperationsFactory = @MainActor (
    WKWebView
) -> any VoiceWebViewOperating

@MainActor
final class VoiceWebViewOperations: VoiceWebViewOperating {
    init(webView: WKWebView)
}

@MainActor
final class VoiceWebViewHost: NSObject, VoiceMediaHosting {
    typealias EventHandler = @MainActor (VoiceMediaEvent) -> Void

    init?(
        generation: UInt64,
        bundle: Bundle,
        mount: any VoiceMediaViewMounting,
        eventHandler: @escaping EventHandler,
        operationsFactory: @escaping VoiceWebViewOperationsFactory,
        sleep: @escaping VoiceHostSleeping,
        cleanupTimeout: Duration = .seconds(1)
    )

    static func makeConfiguration(
        userContentController: WKUserContentController
    ) -> WKWebViewConfiguration
    static var displayCaptureGuardSource: String { get }
    static func resourceURL(in bundle: Bundle) -> URL?
}
```

Production construction supplies the concrete operations wrapper and
`{ try await Task.sleep(for: $0) }`; tests inject both seams explicitly.
`VoiceWebViewOperations` holds the `WKWebView` weakly so the injected
operations seam does not add an ownership cycle. The failable initializer
returns nil before mounting anything when the exact
bundled resource cannot be validated. Tests therefore control script results,
capture state, and time without depending on a real microphone.

`VoiceWebViewHost` owns a one-point transparent, non-hit-testable `WKWebView`
mounted through a weak `VoiceMediaViewMounting` reference. Task 12 makes the
always-live `CharacterPanel` the production mount; collapsible conversation and
settings panels never own media. The mount owns only view placement, while the
coordinator/host retain media state, avoiding a cycle.

- [ ] **Step 1: Write configuration, resource, and surface tests**

Assert:

```swift
let configuration = VoiceWebViewHost.makeConfiguration(
    userContentController: WKUserContentController()
)
XCTAssertFalse(configuration.websiteDataStore.isPersistent)
XCTAssertEqual(configuration.mediaTypesRequiringUserActionForPlayback, [])
XCTAssertFalse(configuration.allowsAirPlayForMediaPlayback)
XCTAssertFalse(configuration.preferences.javaScriptCanOpenWindowsAutomatically)
XCTAssertFalse(configuration.preferences.isTextInteractionEnabled)
XCTAssertFalse(configuration.preferences.isElementFullscreenEnabled)
```

Assert the configuration installs exactly one main-frame-only page-world
`WKUserScript` at document start. Its fixed source attempts to define
`navigator.mediaDevices.getDisplayMedia` as `undefined`, nonwritable, and
nonconfigurable without emitting an error or importing code. The later
bootstrap probe must fail closed unless that exact guard is observable; the
source's mere presence is not treated as enforcement.

Assert `resourceURL` resolves only `Voice/voice.html`, and its siblings are
`voice-runtime.mjs` and `voice-page.mjs`. Assert the loaded read-access URL is
exactly the containing built `Contents/Resources/Voice` directory.
Reject a missing file, symlink, nonregular file, or any resolved path outside
that exact directory.

Instantiate the host with a test bundle/fixture and assert:

- a fake live mount receives one transparent one-point media view;
- web view `hitTest` returns nil;
- web view/container are not accessibility elements and expose no accessibility children;
- the configuration is not the character configuration;
- `CharacterWebViewHost` still denies every media capture type.

- [ ] **Step 2: Write exhaustive one-shot capture-policy tests**

Extract a pure internal policy:

```swift
struct VoiceCapturePermissionContext: Equatable {
    let armedGeneration: UInt64?
    let currentGeneration: UInt64
    let isCurrentWebView: Bool
    let isMainFrame: Bool
    let frameURL: URL?
    let documentURL: URL
    let originProtocol: String
    let captureType: WKMediaCaptureType
}

enum VoiceCapturePermissionPolicy {
    static func decision(
        for context: VoiceCapturePermissionContext
    ) -> WKPermissionDecision
}
```

Only current web view + current armed generation + main frame + exact
standardized document URL + `file` origin + `.microphone` returns `.grant`.
Assert `.deny` for camera, combined camera/microphone, subframe, stale
generation, foreign URL, foreign scheme/origin, unarmed, and other web view.
`WKMediaCaptureType` has no display-capture case; enforce display denial through
the document-start page-world guard plus bootstrap verification and include an
OS-prompt check in Task 13's manual matrix rather than inventing a native enum
case.

The delegate consumes its one-shot arm before invoking the decision handler whether policy grants or denies. A second identical callback must deny.

- [ ] **Step 3: Write bridge-schema and structured-command tests**

Use a test web view subclass or command spy. Assert:

- messages must be dictionaries under 272 KiB;
- generation must be a canonical unsigned-decimal string fitting `UInt64`;
- event type/state must be one of the declared values;
- error text is sanitized/bounded to 8 KiB;
- stale generations produce no event;
- offer/answer over 256 KiB are rejected without echoing content;
- native commands use `callAsyncJavaScript(_:arguments:in:contentWorld:)` with `generation`, `sdp`, and `muted` in the arguments dictionary;
- SDP never appears interpolated in JavaScript source.

The exact command bodies are:

```swift
"return await globalThis.desktopPetVoice.start(generation)"
"return await globalThis.desktopPetVoice.applyAnswer(generation, sdp)"
"return await globalThis.desktopPetVoice.setMuted(generation, muted)"
"return await globalThis.desktopPetVoice.stopMedia(generation)"
"return await globalThis.desktopPetVoice.closeTransport(generation)"
```

- [ ] **Step 4: Run host tests and verify the host is absent**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests \
  -only-testing:DesktopPetTests/CharacterWebViewHostTests
```

Expected: FAIL because `VoiceWebViewHost` does not exist.

- [ ] **Step 5: Implement the isolated configuration and denial surface**

Mirror the proven weak-handler and exact-document patterns in `CharacterWebViewHost` without sharing its configuration or permission delegate. Use:

```swift
configuration.websiteDataStore = .nonPersistent()
configuration.mediaTypesRequiringUserActionForPlayback = []
configuration.allowsAirPlayForMediaPlayback = false
```

Install one page-world, main-frame-only `.atDocumentStart` user script whose
fixed source is:

```javascript
(() => {
  const devices = navigator.mediaDevices;
  if (!devices) return;
  try {
    Object.defineProperty(devices, "getDisplayMedia", {
      value: undefined,
      writable: false,
      configurable: false,
      enumerable: false,
    });
  } catch {}
})();
```

The empty catch exposes no data; the bootstrap probe fails closed if WebKit
prevented the guard.

Load once:

```swift
webView.loadFileURL(
    documentURL,
    allowingReadAccessTo: documentURL.deletingLastPathComponent()
)
```

Deny:

- every top-level navigation except the one initial exact local document
  (module imports are subresources, not navigation-policy exceptions);
- user-initiated/external navigation and downloads;
- new windows;
- JavaScript alerts, confirms, and prompts;
- authentication challenges;
- file selection/open panels.

Use a weak `WKScriptMessageHandler` proxy and one handler named `desktopPetVoice`. Never install a world-wide script API beyond the page-owned object.

Implement both `WKNavigationDelegate` download-conversion methods and
`WKDownloadDelegate` failure/response methods so every download is cancelled
and detached defensively.

- [ ] **Step 6: Implement media commands and local-first teardown**

`requestOffer` first awaits an exact-document `didFinish` continuation, then
uses structured JavaScript to prove
`typeof globalThis.desktopPetVoice.start === "function"` and to prove
`getDisplayMedia` is an own, nonconfigurable `undefined` property on the page's
`navigator.mediaDevices`. Only then does it arm exactly one permission and
invoke start. Navigation completion alone is not page readiness, and permission
wait remains unbounded until capture begins.
Validate the returned dictionary has only bounded string `sdp` and reject stale
completion. `applyAnswer` and `setMuted` validate generation before calling
JavaScript.

Readiness is a one-shot native latch, not a bare continuation. Exact
`didFinish` resolves it even if it happened before `requestOffer`; provisional
or committed navigation failure, content-process termination, End, disposal,
or task cancellation settles every waiter exactly once. Bootstrap and start
commands race the same host cancellation latch, so their native-facing async
calls return promptly even if a late WebKit callback cannot itself be
cancelled. Every late callback is generation-checked and discarded.

`stopLocalMedia` is synchronous and idempotent:

1. Disarm and consume permission immediately.
2. Return an existing local-stop task on repeats.
3. Start native capture release and JavaScript `stopMedia` concurrently; never
   await either before starting the other.
4. Request native `.muted` as immediate defense in depth, then `.none`.
5. If script `start` was invoked, require JavaScript stop acknowledgement plus
   native `microphoneCaptureState == .none` within one injected second. If End
   happened before script start, settle readiness/bootstrap, request native
   `.none`, and do not require a nonexistent runtime acknowledgement.
6. On that one-second deadline, immediately stop loading, remove/unmount and
   release the WebView, null all delegates/handlers, and return
   `captureDidNotRelease`; never keep possible capture alive for the remote
   2/20-second barrier.
7. Treat Web content-process termination/destroy fallback as capture release
   while still emitting its voice-local failure.

Inject capture-state set/read operations and the short sleep function so tests
control the one-second bound without wall-clock sleeps. A hung native completion
must not delay the JavaScript source-track stop.

`closeTransport` returns one stored idempotent task that invokes the separate
structured command and closes the data channel/peer only after the
coordinator's explicit-stop barrier or terminal deadline. Bound an unresponsive
WebKit completion with the same injected one-second host clock, then permit
disposal as the final process-release fallback. It does not repeat local
capture work. If the local-release deadline already force-destroyed the
WebView, `closeTransport` returns an already-completed task.

On successful local release, do not remove the bridge or destroy the web view
during `stopLocalMedia`.
`dispose` requires the close task to have been started, calls it defensively if
not, removes the script handler, nulls
delegates/event handler, unmounts the media view, and releases the web view
after coordinator barriers settle.

`webViewWebContentProcessDidTerminate` and media failure callbacks emit generation-bound events. Unknown or oversized script messages are rejected without logging their body.

- [ ] **Step 7: Add teardown and policy-regression tests**

Cover repeated local stop, stop during pending permission/offer/ICE/answer,
End before `didFinish`, End during the bootstrap probe, navigation failure,
stale promise/event suppression, concurrent native/JavaScript release, native
capture `.none` verification, forced WebView destruction at the one-second
local-release deadline while remote close is still stalled, peer/channel
retention until `closeTransport` after successful release, process termination,
bootstrap failure, deallocation of weak handler/host, download cancellation,
and no navigation/capture policy change in the character host.

Add one real, noncapturing hosted-page test: load the built `Voice/voice.html`
in an actual configured `WKWebView`, wait for exact `didFinish`, and evaluate
that the ES-module adapter published all five `desktopPetVoice` functions and
that the nonconfigurable display-capture guard is active before any permission
arm. This test never calls `start` or requests microphone access; it catches
file-URL module, CSP, resource-layout, and document-start injection failures.

- [ ] **Step 8: Run host and JavaScript suites**

Run:

```bash
node --test VoiceTests/voice-runtime.test.mjs
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests \
  -only-testing:DesktopPetTests/CharacterWebViewHostTests
```

Expected: PASS; local teardown releases capture and the character host remains capture-free.

- [ ] **Step 9: Commit the native media sandbox**

```bash
git add DesktopPet/Voice/VoiceWebViewHost.swift \
  DesktopPetTests/VoiceWebViewHostTests.swift \
  DesktopPetTests/CharacterWebViewHostTests.swift
git commit -m "feat: add hardened voice WebView host"
```

---

### Task 7: Coordinator state, eligibility, and startup milestones

**Files:**
- Create: `DesktopPet/Voice/LiveVoiceCoordinator.swift`
- Create: `DesktopPetTests/LiveVoiceCoordinatorTests.swift`
- Modify: `DesktopPet/Voice/LiveVoiceModels.swift`

**Interfaces:**

```swift
enum VoiceRetryGate: Equatable, Sendable {
    case allowed
    case reconnectRequired
}

struct VoiceFailure: Equatable, Sendable {
    let message: String
    let retryGate: VoiceRetryGate
}

struct LiveVoiceCaption: Equatable, Sendable {
    let role: RealtimeTranscriptRole
    let text: String
    let isFinal: Bool
    let wasTruncated: Bool
    let revision: UInt64
}

struct LiveVoicePresentation: Equatable, Sendable {
    let state: LiveVoiceState
    let userCaption: LiveVoiceCaption?
    let assistantCaption: LiveVoiceCaption?

    var blocksTyping: Bool { get }
    var assistantIsSpeaking: Bool { get }
    var canRetry: Bool { get }
}

enum LiveVoiceState: Equatable, Sendable {
    case unavailable(VoiceUnavailableReason)
    case idle
    case requestingPermission
    case connecting
    case listening(muted: Bool)
    case speaking(muted: Bool)
    case stopping
    case failed(VoiceFailure)
}

struct LiveVoiceStartContext: Equatable, Sendable {
    let connectionIsReady: Bool
    let availability: LiveVoiceAvailability
    let threadID: String?
    let isSwitchingThread: Bool
    let isSubmittingInput: Bool
    let isTurnActive: Bool
}

protocol LiveVoiceRemoteServing: Sendable {
    func startRealtime(threadID: String, offerSDP: String) async throws
    func stopRealtime(threadID: String) async throws
}

protocol LiveVoiceSleeping: Sendable {
    func sleep(for duration: Duration) async throws
}

struct ContinuousLiveVoiceSleeper: LiveVoiceSleeping {
    func sleep(for duration: Duration) async throws {
        try await Task.sleep(for: duration)
    }
}

@MainActor
final class LiveVoiceCoordinator: ObservableObject {
    typealias HostFactory = @MainActor (
        _ generation: UInt64,
        _ mount: any VoiceMediaViewMounting,
        _ eventHandler: @escaping VoiceWebViewHost.EventHandler
    ) throws -> any VoiceMediaHosting

    @Published private(set) var presentation: LiveVoicePresentation
    var state: LiveVoiceState { presentation.state }

    init(
        hostFactory: @escaping HostFactory,
        sleeper: any LiveVoiceSleeping = ContinuousLiveVoiceSleeper(),
        negotiationTimeout: Duration = .seconds(20),
        stopTimeout: Duration = .seconds(2),
        captionPublishInterval: Duration = .milliseconds(100),
        speechTail: Duration = .milliseconds(300)
    )

    static func live(bundle: Bundle = .main) -> LiveVoiceCoordinator

    func installMediaMount(_ mount: (any VoiceMediaViewMounting)?)

    @discardableResult
    func start(
        context: LiveVoiceStartContext,
        remote: any LiveVoiceRemoteServing
    ) -> Bool

    func consume(
        _ event: CodexRealtimeEvent,
        selectedThreadID: String?
    )

    func consumeProtocolError(threadID: String?, message: String)
    func consumeMediaEvent(_ event: VoiceMediaEvent)
}
```

The initializer publishes
`LiveVoicePresentation(state: .unavailable(.notConnected), userCaption: nil,
assistantCaption: nil)` until `PetSession` supplies connection availability.

Internal startup milestones are one record, not published booleans:

```swift
private struct StartupMilestones {
    var requestAccepted = false
    var startedValidated = false
    var answerApplied = false
    var peerConnected = false

    var isMediaReady: Bool {
        requestAccepted && startedValidated && answerApplied && peerConnected
    }
}
```

Introduce the retained teardown shape now so Task 7 compiles and voice-local
startup failures can conservatively remember a sent start; Task 9 completes its
reduction:

```swift
private struct RemoteTeardownContext {
    let threadID: String
    let generation: UInt64
    let remote: any LiveVoiceRemoteServing
    var startMayHaveBeenSent: Bool
    var requestAccepted: Bool
    var startedValidated: Bool
    var stopEnqueued: Bool
    var requestedCloseSeen: Bool
    var observedAbnormalClose: VoiceFailure?
    var terminalFailure: VoiceFailure?
}
```

- [ ] **Step 1: Build deterministic fakes and failing eligibility tests**

Create:

- `FakeVoiceMediaHost` with manually resumed offer/answer/local-stop
  continuations and recorded mute/close-transport/dispose calls;
- `FakeLiveVoiceRemote` with manually resumed start/stop continuations and recorded requests;
- `ManualLiveVoiceSleeper` that records requested durations and can fire/cancel them explicitly.

Table-drive `start` rejection for unavailable, disconnected, no thread,
switching, submitting, ordinary local turn, ordinary external turn, missing
live media mount, every active/stopping state, `.failed(.reconnectRequired)`,
and `.failed(.allowed)` whose old host/local or remote teardown is not yet
terminal. Assert rejection creates no host, no capture request, and no RPC.

Assert eligible idle start synchronously changes to `.requestingPermission`, increments generation, creates/mounts one host, and requests an offer once.
Also assert a terminal `.failed(.allowed)` state with no retained host or
teardown accepts the same explicit start action; clear the old failure/captions
as part of that transition. This is the only non-idle start path.

Construct `LiveVoiceCoordinator.live(bundle:)` without starting it and assert
it creates no WebView or capture. Its exact production `HostFactory` calls the
Task 6 `VoiceWebViewHost` initializer with `VoiceWebViewOperations`,
`Task.sleep(for:)`, and the supplied bundle; a nil host maps to
`.resourceUnavailable`.

- [ ] **Step 2: Add failing startup-order tests**

Cover all meaningful orderings:

- start response before/after `started`;
- SDP before/after `started`;
- peer connected before/after answer application;
- duplicate matching notifications;
- selected-thread mismatch;
- started V1/V2/future version;
- non-null session ID not equal to selected thread;
- capture denial/offer failure;
- answer failure;
- peer disconnected/failed/closed;
- realtime error before and after request response;
- asynchronous incompatible configured-voice error;
- asynchronous nonconversational configured-mode error;
- malformed realtime notification with matching thread;
- malformed realtime notification without a recoverable thread ID while one
  voice session is active;
- malformed realtime notification for another known thread, which is ignored.

For every success ordering assert state remains `.connecting` until all four milestones are true. The `{}` start response alone must never enter listening.

- [ ] **Step 3: Add the capture-relative negotiation deadline test**

Assert no timeout is scheduled while `getUserMedia` is pending. Emit
`.captureStarted(generation:)` and assert exactly one 20-second sleep is
scheduled. Fire it while any milestone is absent and assert local media stop
starts and voice fails. Complete all milestones first and assert the deadline
is cancelled.

- [ ] **Step 4: Run coordinator tests and verify failure**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests
```

Expected: FAIL because the coordinator does not exist.

- [ ] **Step 5: Implement one main-actor state machine and effect ownership**

The coordinator owns:

```swift
private var generation: UInt64 = 0
private var host: (any VoiceMediaHosting)?
private weak var mediaMount: (any VoiceMediaViewMounting)?
private var startup: StartupContext?
private var remoteTeardown: RemoteTeardownContext?
private var startupTask: Task<Void, Never>?
private var negotiationDeadlineTask: Task<Void, Never>?
private var localMediaStopTask: Task<Result<Void, VoiceMediaHostError>, Never>?
```

Define the production composition exactly once:

```swift
static func live(bundle: Bundle = .main) -> LiveVoiceCoordinator {
    LiveVoiceCoordinator(
        hostFactory: { generation, mount, eventHandler in
            guard let host = VoiceWebViewHost(
                generation: generation,
                bundle: bundle,
                mount: mount,
                eventHandler: eventHandler,
                operationsFactory: { VoiceWebViewOperations(webView: $0) },
                sleep: { try await Task.sleep(for: $0) }
            ) else {
                throw VoiceMediaHostError.resourceUnavailable
            }
            return host
        }
    )
}
```

`start` performs only synchronous validation/state setup and launches one
`startupTask`. The task awaits `host.requestOffer`, then returns to `MainActor`
for generation validation. In that same task, set
`startMayHaveBeenSent = true` immediately before directly invoking and awaiting
`remote.startRealtime`; do not create a second task for the remote call. The
actor-method invocation is therefore enqueued before End can enqueue stop.
Never store or publish offer SDP after passing it into `startRealtime`.

Every async continuation rechecks generation, thread ID, active startup record,
and task cancellation. A stale offer completion triggers host local media stop
and is otherwise ignored.

`consume` and `consumeMediaEvent` synchronously validate/reduce/enqueue effects and return. Answer application runs in a new owned task; it never executes inline in the app-server callback.

Validate `started` as exact V3 and require a non-null session ID to equal the selected thread because the request omitted an override. Treat a null session ID as valid. Ignore events for unrelated threads unless Task 9's retained teardown record owns that old thread.

When all milestones become true, cancel the negotiation deadline and enter `.listening(muted: false)`. This state does not claim sideband readiness; a later realtime error still fails voice.

- [ ] **Step 6: Make startup failure local and text-safe**

All media/protocol/negotiation failures:

1. sanitize to one bounded `VoiceFailure`;
2. invalidate the media generation;
3. start local media stop immediately;
4. enqueue remote cleanup only if start was sent;
5. leave the remote app-server connected;
6. never restart.

Task 9 will finish the remote close barrier. Until then, tests may assert `.stopping` followed by the injected failure once no remote session was sent.

- [ ] **Step 7: Run coordinator and protocol suites**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests \
  -only-testing:DesktopPetTests/CodexRealtimeMapperTests
```

Expected: PASS for eligibility, milestone ordering, capture-relative timeout, and voice-local failures.

- [ ] **Step 8: Commit coordinator startup**

```bash
git add DesktopPet/Voice/LiveVoiceCoordinator.swift \
  DesktopPet/Voice/LiveVoiceModels.swift \
  DesktopPetTests/LiveVoiceCoordinatorTests.swift
git commit -m "feat: coordinate V3 voice startup"
```

---

### Task 8: Bounded captions, semantic speaking, and real track mute

**Files:**
- Modify: `DesktopPet/Voice/LiveVoiceModels.swift`
- Modify: `DesktopPet/Voice/LiveVoiceCoordinator.swift`
- Modify: `DesktopPetTests/LiveVoiceCoordinatorTests.swift`

**Interfaces:**

Add coordinator entry points:

```swift
@discardableResult
func toggleMute() -> Bool

@discardableResult
func setMuted(_ muted: Bool) -> Bool
```

The published `LiveVoicePresentation` is the only UI projection. Its computed
rules are:

```swift
var blocksTyping: Bool {
    switch state {
    case .requestingPermission, .connecting, .listening, .speaking, .stopping:
        true
    case .unavailable, .idle, .failed:
        false
    }
}

var assistantIsSpeaking: Bool {
    if case .speaking = state { return true }
    return false
}

var canRetry: Bool {
    if case let .failed(failure) = state {
        return failure.retryGate == .allowed
    }
    return false
}
```

- [ ] **Step 1: Add failing cumulative-bound and coalescing tests**

Drive transcript events through the coordinator and assert:

- matching transcripts are accepted only in listening/speaking, not while
  connecting, stopping, failed, or for another thread;
- only the latest user utterance and latest assistant utterance exist;
- cumulative deltas for either role never exceed 32 KiB including a visible
  truncation marker;
- many individually valid 32 KiB deltas cannot grow retained memory;
- multi-byte truncation is valid UTF-8 and sets `wasTruncated`;
- an upstream `BoundedRealtimeText.wasTruncated` propagates to the caption;
- unknown roles never reach the coordinator because Task 2 ignored them;
- a `done` event replaces, rather than appends to, accumulated delta text;
- the first delta after a final caption begins a fresh utterance for that role;
- captions clear on End, failure, task change, and connection reset.

With `ManualLiveVoiceSleeper`, emit ten deltas inside one 100 ms interval and
assert only one caption publication occurs. Fire the interval and assert the
latest bounded text publishes. A final event cancels pending delta publication
and publishes its final caption immediately exactly once.

- [ ] **Step 2: Add failing speaking/tail tests**

Assert:

- assistant delta changes listening to speaking immediately;
- user delta never changes listening to speaking;
- assistant done retains speaking for exactly one injected 300 ms tail;
- a newer assistant delta cancels/replaces the old tail generation;
- tail expiry returns to listening while preserving mute;
- realtime error, peer failure, End, or task reset bypasses/cancels the tail;
- sideband can fail after media-connected listening and the later error remains
  authoritative.

- [ ] **Step 3: Add failing source-track mute tests**

From listening and speaking, call mute/unmute and assert the current host
receives `setMuted(true/false)`. State changes only after the generation-bound
host command succeeds. A stale completion cannot mutate a newer session.
Failure of the host mute command triggers the normal voice-local failure path
and local media stop.

Assert mute is rejected during unavailable, idle, permission, connecting,
stopping, and failed states. Repeated requests for the already effective value
produce no host call.

- [ ] **Step 4: Run focused coordinator tests and verify failure**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests
```

Expected: FAIL because captions, coalescing, speaking tail, and mute reduction
are not implemented.

- [ ] **Step 5: Implement one bounded accumulator per recognized role**

Use a private value with:

```swift
private struct CaptionAccumulator {
    var text = ""
    var wasTruncated = false
    var revision: UInt64 = 0

    mutating func append(_ fragment: BoundedRealtimeText)
    mutating func replace(with final: BoundedRealtimeText)
    mutating func clear()
}
```

`append` uses `RealtimeLimits.utf8Prefix`, reserving bytes for `"…"` whenever
truncation is required; after truncation it ignores further deltas for that
utterance. If the current role caption is final, `append` clears it before
starting the next utterance. `replace` discards the accumulated delta, applies
the same total bound, and increments revision. A published caption includes its
role, finality, truncation bit, and revision.

Keep raw accumulator state private. Never copy it into `PetSession.responseText`,
`composerText`, recent threads, preferences, errors, or logs.

- [ ] **Step 6: Implement injected coalescing and semantic speaking**

Maintain one cancellable caption publication task. Delta reduction mutates the
bounded accumulator synchronously, then schedules at most one 100 ms publish.
Final reduction cancels that task and publishes immediately.

Maintain a separate speaking-tail generation/task. Assistant delta cancels the
old tail and enters speaking. Assistant done schedules 300 ms. No audio frame,
volume meter, raw data-channel event, or ordinary item event influences this
state.

- [ ] **Step 7: Implement generation-bound host mute**

Enqueue one owned mute task. On successful current-generation completion,
replace only the `muted` associated value of listening/speaking. On failure,
enter the common voice failure/end path. Do not implement mute by recording,
buffering, or discarding audio after capture.

- [ ] **Step 8: Run coordinator tests**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests
```

Expected: PASS for cumulative bounds, 100 ms publication, final replacement,
300 ms speaking tail, and actual track mute delegation.

- [ ] **Step 9: Commit voice presentation behavior**

```bash
git add DesktopPet/Voice/LiveVoiceModels.swift \
  DesktopPet/Voice/LiveVoiceCoordinator.swift \
  DesktopPetTests/LiveVoiceCoordinatorTests.swift
git commit -m "feat: add bounded live voice presentation"
```

---

### Task 9: Idempotent End and remote close barrier

**Files:**
- Modify: `DesktopPet/Voice/LiveVoiceModels.swift`
- Modify: `DesktopPet/Voice/LiveVoiceCoordinator.swift`
- Modify: `DesktopPetTests/LiveVoiceCoordinatorTests.swift`

**Interfaces:**

```swift
enum LiveVoiceEndReason: Equatable, Sendable {
    case user
    case selectionChange
    case disconnect
    case reconnect
    case systemSleep
    case sessionLock
    case mediaProcessTermination
    case applicationTermination
    case failure(VoiceFailure)
}

@MainActor
extension LiveVoiceCoordinator {
    func end(reason: LiveVoiceEndReason)
    func waitForLocalMediaStop() async
    func waitForRemoteTeardown() async
    func connectionDidReset(availability: LiveVoiceAvailability)
}
```

Complete the retained remote record introduced in Task 7; it contains no
media, SDP, caption, or session object:

```swift
private struct RemoteTeardownContext {
    let threadID: String
    let generation: UInt64
    let remote: any LiveVoiceRemoteServing
    var startMayHaveBeenSent: Bool
    var requestAccepted: Bool
    var startedValidated: Bool
    var stopEnqueued: Bool
    var requestedCloseSeen: Bool
    var observedAbnormalClose: VoiceFailure?
    var terminalFailure: VoiceFailure?
}
```

- [ ] **Step 1: Add failing local-first and duplicate-End tests**

For End during permission, offer, ICE, start RPC, started-only, SDP-only,
answer, peer connecting, listening, speaking, muted, failed, and stopping,
assert:

1. generation invalidates synchronously;
2. permission arm is consumed;
3. `stopLocalMedia` starts before any remote stop;
4. captions and speaking clear;
5. exactly one realtime stop is ever enqueued;
6. duplicate End reuses local/remote teardown work;
7. peer/channel remain open until a terminal remote barrier/deadline;
8. `turn/interrupt` is never invoked.

If start never reached the app-server, local-stop completion returns to idle
without sending stop. If a failure caused End, preserve that bounded failure
instead of returning idle.

- [ ] **Step 2: Add failing stalled-start and late-event tests**

Cover:

- End after start invocation but before response;
- start waiter cancellation after its write may already be enqueued;
- stop request observed after start in exact wire order;
- offer completion and immediate End before a hypothetical separately
  scheduled remote task could run; the single startup task must still enter
  `startRealtime` before End can enter `stopRealtime`;
- stop queued behind a stalled start while local capture is already released;
- late start acceptance;
- late matching `started`;
- late SDP discarded without calling `applyAnswer`;
- late start error;
- duplicate started/SDP/error;
- repeated End before and after late events.

An enqueued start is conservatively treated as possibly sent even when its
caller was cancelled. A late `started` never recreates media; the one already
enqueued stop drains it.

- [ ] **Step 3: Add failing close-reason/barrier tests**

Table-drive:

- explicit End + `closed("requested")` -> idle after local stop;
- `closed("transport_closed")` followed by `closed("requested")` -> idle, with
  restart blocked until requested;
- null/unknown/error close -> record closed-but-abnormal failure;
- unsolicited requested close while no explicit stop is enqueued ->
  closed-but-abnormal failure;
- unsolicited transport-closed while active -> closed-but-abnormal failure;
- error notification before/after a close;
- stop response failure before a valid requested close -> requested close wins;
- stop response success without close -> still blocked;
- explicit End + only `transport_closed` + deadline -> remote-state-unknown
  with reconnect required, because the same-thread `requested` barrier never
  arrived;
- duplicate requested close -> one terminal transition;
- unrelated thread close -> ignored;
- old-thread close -> consumed by its retained teardown record.

When stop was enqueued, `requested` is the normal explicit-stop barrier.
An earlier `transport_closed` caused by local media shutdown is superseded by a
later requested close. Null, unknown, or error close remains an abnormal
failure even if requested later drains the duplicate. Those abnormal
well-formed closes prove remote closure and permit retry after the
barrier/deadline, but do not turn the session into idle. A solicited
`transport_closed` is the deliberate exception: because Codex can still emit a
duplicate `requested` with no session ID, it never makes a deadline-based
same-thread retry safe.

- [ ] **Step 4: Add failing deadline and restart-gate tests**

Assert:

- before start acceptance/started, the retained teardown uses the original
  capture-relative 20-second deadline;
- after request acceptance or validated started, it uses one injected
  two-second stop deadline;
- a deadline with no close produces
  `VoiceFailure(retryGate: .reconnectRequired)`;
- a deadline after an abnormal well-formed close produces the recorded failure
  with `.allowed`;
- no second start is allowed while remote teardown is unresolved;
- after a well-formed abnormal close and completed local/host teardown,
  explicit retry from `.failed(.allowed)` creates exactly one fresh generation;
- retry from `.failed(.reconnectRequired)` remains rejected;
- `connectionDidReset` proves the old app-server session is gone, closes and
  disposes the host, clears remote-unknown, and returns to idle/unavailable
  without auto-starting;
- local media release failure also blocks normal idle and is surfaced.

- [ ] **Step 5: Run coordinator race tests and verify failure**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests
```

Expected: FAIL because End and remote teardown are not complete.

- [ ] **Step 6: Implement synchronous invalidation and split cleanup**

`end` synchronously:

1. increments/invalidate media generation;
2. cancels startup, caption, speaking, and mute tasks;
3. changes presentation to stopping;
4. clears captions;
5. calls `host.stopLocalMedia()`;
6. creates/updates one remote teardown record;
7. enqueues at most one `stopRealtime`.

Do not await any of those effects in the reducer. After successful verified
local release, keep the noncapturing host mounted. If local release reaches its
one-second safety deadline, the host has already force-destroyed/unmounted its
WebView; immediately drop the coordinator's host reference, preserve the local
failure, and retain only the payload-free remote teardown record. Never wait
for the remote barrier before that forced release.

For a successfully retained host, an owned terminal effect awaits
`host.closeTransport().value` and then call `host.dispose()` only after:

- local media stop has settled; and
- requested close, abnormal terminal barrier, applicable deadline, or complete
  app-server reset has settled.

The terminal effect treats an already force-disposed host as complete and does
not recreate one merely to close transport.

- [ ] **Step 7: Implement remote barrier precedence**

For user/selection/lifecycle End, requested close yields idle only when no
failure is retained. `transport_closed` is provisional while requested may
still follow and is not enough to isolate a later same-thread generation. If
the applicable deadline expires without `requested`, produce
`remoteStateUnknown` with reconnect required. Error/null/unknown/unsolicited
closure stores an abnormal failure.
Remote error immediately starts local cleanup and one stop but still returns
from event reduction without awaiting either.

Stop RPC success is diagnostic only. Stop RPC failure is retained only if no
stronger close/connection reset later settles ownership. Never include SDP,
captions, media descriptions, or raw events in the failure.

- [ ] **Step 8: Implement waiters without retaining media payloads**

`waitForLocalMediaStop` and `waitForRemoteTeardown` use generation-bound
one-shot continuations/tasks that resolve immediately if already terminal.
They are orchestration barriers for `PetSession`; they do not change state,
retry, or send another stop.

- [ ] **Step 9: Run the complete coordinator suite**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests
```

Expected: PASS for every stop-before-start, duplicate-close, timeout, and
restart-gate path; peer/channel close only after the terminal barrier.

- [ ] **Step 10: Commit deterministic teardown**

```bash
git add DesktopPet/Voice/LiveVoiceModels.swift \
  DesktopPet/Voice/LiveVoiceCoordinator.swift \
  DesktopPetTests/LiveVoiceCoordinatorTests.swift
git commit -m "feat: make live voice teardown deterministic"
```

---

### Task 10: `PetSession` authority and ordered lifecycle integration

**Files:**
- Modify: `DesktopPet/Voice/LiveVoiceModels.swift`
- Modify: `DesktopPet/Voice/LiveVoiceCoordinator.swift`
- Modify: `DesktopPet/Session/PetSession.swift`
- Modify: `DesktopPetTests/PetSessionTests.swift`

**Interfaces:**

Make the service composition explicit:

```swift
protocol CodexServing: LiveVoiceRemoteServing, Sendable {
    // existing methods remain unchanged
}
```

Expose one coordinator from the session:

```swift
@MainActor
final class PetSession: ObservableObject {
    let liveVoice: LiveVoiceCoordinator

    @discardableResult
    func startVoice() -> Bool
    func endVoice()
    func toggleVoiceMute()
    func stopVoiceForLifecycle(_ reason: LiveVoiceEndReason)
}
```

Add a synchronous availability/reset entry:

```swift
func connectionDidReset(availability: LiveVoiceAvailability)
```

- [ ] **Step 1: Add failing ownership and start-context tests**

Inject a real coordinator with fake host/sleeper plus `FakeCodexService`. Assert
`PetSession.startVoice()` supplies:

- current connected state;
- exact typed availability from `ConnectionInfo`;
- selected thread ID;
- switching/submitting flags;
- ordinary `isTurnActive`, regardless of pet ownership.

Assert voice cannot start before connection, before task selection, during a
pet-owned turn, or during an external turn. An exact available idle task starts
once. After driving a retry-allowed terminal failure, the same
`PetSession.startVoice()` entry point starts one fresh generation; a
reconnect-required failure does not. There is no protocol/version parsing in
UI/session code.

- [ ] **Step 2: Add failing synchronous event-routing/deadlock tests**

For `.realtime` and `.realtimeProtocolError`, assert `PetSession.receive`
reduces into `liveVoice` and returns before any fake host answer or remote stop
continuation is resumed. Script the transport so a stop response is queued
behind the notification whose reducer initiated End; prove ordered event
delivery does not deadlock.

Realtime events must bypass `bufferedSelectionEvents`,
`provisionalTurnEvents`, `turnIdentity`, and `bufferableThreadID`. An old-thread
close still routes to the coordinator's retained teardown record after the
selected thread changes.

- [ ] **Step 3: Add failing selection/reset ordering tests**

Use one shared action log. For new task, folder change, recent-thread resume,
reconnect, shutdown, and disconnect assert:

- voice generation invalidates before the first awaited service operation;
- local media stop begins before remote stop;
- thread replacement waits for `waitForRemoteTeardown` before calling
  `startThread`/`resumeThread`;
- connection reset starts local cleanup before `service.disconnect`;
- after service disconnect/process loss, `connectionDidReset` clears the old
  remote uncertainty;
- wake, unlock, and successful reconnect do not restart voice.

If thread replacement fails, voice remains ended and the old selected thread
remains transactionally selected under existing behavior.

- [ ] **Step 4: Add failing programmatic typing/privacy tests**

Do not rely only on a disabled text field. Call `session.send()` directly in
permission, connecting, listening, speaking, muted, and stopping states and
assert it returns false without clearing or submitting the draft. Failed or
unavailable voice leaves text send usable.

Drive user/assistant captions and assert:

- `composerText` unchanged;
- `responseText` unchanged;
- `responseRevision` unchanged;
- `recentThreads` unchanged;
- persisted `PetPreferences` bytes unchanged;
- `lastError` and `operationalError` unchanged by a voice-local failure.

- [ ] **Step 5: Add delegated-turn ownership regression tests**

During active voice, emit an ordinary delegated `turn/started` and normal item,
approval, completion notifications. Assert:

- `petOwnedTurnID == nil`;
- external task health/activity remains visible;
- delegated agent delta does not enter `responseText`;
- detailed tool activity does not enter the pet-owned tool list;
- native approval request remains actionable and can be answered only through
  existing `answer`;
- `session.stop()` returns false and End Voice never sends `turn/interrupt`;
- the delegated ordinary turn can remain active and complete after voice End;
- ending an unfinished utterance creates no synthetic turn, message, or
  transcript tail.

- [ ] **Step 6: Run session tests and verify failure**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/PetSessionTests
```

Expected: FAIL because the session does not own or route voice.

- [ ] **Step 7: Compose and expose one coordinator**

Extend the designated session initializer with an optional injected
`LiveVoiceCoordinator`; construct `.live()` only when absent. The convenience
initializer continues creating one live `CodexAppServer` and no other process.

`startVoice` builds `LiveVoiceStartContext` from authoritative fields and passes
the current service. `endVoice`, `toggleVoiceMute`, and lifecycle stop are
synchronous coordinator reductions.

After connect returns `ConnectionInfo`, call `connectionDidReset` with its typed
availability before exposing start controls. A failed/disconnected connection
uses `.unavailable(.notConnected)`.

- [ ] **Step 8: Route realtime events before ordinary buffering**

At the top of `receive`:

```swift
switch event {
case let .realtime(realtime):
    liveVoice.consume(realtime, selectedThreadID: threadInfo?.id)
    return
case let .realtimeProtocolError(threadID, message):
    liveVoice.consumeProtocolError(threadID: threadID, message: message)
    return
default:
    break
}
```

Then run the existing selection/provisional logic unchanged. Add the two new
cases as `nil`/no-op in every exhaustive ordinary-event helper.

- [ ] **Step 9: Put teardown before selection and connection awaits**

For selection replacement:

```swift
isSwitchingThread = true
liveVoice.end(reason: .selectionChange)
await liveVoice.waitForRemoteTeardown()
let candidate = try await operation()
```

The coordinator already released capture locally while the remote barrier
drained. If it ended with reconnect-required uncertainty, selection may
continue but no new voice start is allowed.

At connect/reconnect/shutdown:

1. synchronously End/invalidate voice;
2. await local media stop;
3. best-effort allow the already-enqueued stop write;
4. disconnect the old service/process;
5. reset coordinator remote ownership;
6. continue existing connection/session cleanup.

Do not wait 20 seconds for a remote close during application quit; process
disconnect itself proves the old realtime session cannot survive.

- [ ] **Step 10: Enforce typing at the session boundary**

Add `!liveVoice.presentation.blocksTyping` to `send` and `steer` guards. Voice
does not add append-text behavior. Keep all existing ordinary turn restoration
and override semantics.

- [ ] **Step 11: Run session and app-server suites**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/PetSessionTests \
  -only-testing:DesktopPetTests/CodexAppServerTests
```

Expected: PASS; realtime reduction is nonblocking, selection teardown is
ordered, and delegated turns retain external ownership/privacy.

- [ ] **Step 12: Commit session integration**

```bash
git add DesktopPet/Voice/LiveVoiceModels.swift \
  DesktopPet/Voice/LiveVoiceCoordinator.swift \
  DesktopPet/Session/PetSession.swift \
  DesktopPetTests/PetSessionTests.swift
git commit -m "feat: integrate live voice with pet session"
```

---

### Task 11: Conversation controls, captions, and accessibility

**Files:**
- Create: `DesktopPet/Conversation/ConversationLiveVoiceControls.swift`
- Create: `DesktopPetTests/ConversationLiveVoiceControlsTests.swift`
- Modify: `DesktopPet/Conversation/ConversationComposer.swift`
- Modify: `DesktopPet/Conversation/ConversationSurfaceView.swift`
- Modify: `DesktopPet/Conversation/ConversationPanelController.swift`
- Modify: `DesktopPet/Conversation/ConversationAccessibility.swift`
- Modify: `DesktopPet/UI/PetRootView.swift`
- Modify: `DesktopPetTests/ConversationComposerTests.swift`
- Modify: `DesktopPetTests/ConversationPanelTests.swift`
- Modify: `DesktopPetTests/ConversationSurfaceModelTests.swift`
- Modify: `DesktopPetTests/ConversationAccessibilityTests.swift`
- Modify: `DesktopPetTests/PetPanelLayoutTests.swift`

**Interfaces:**

```swift
enum ConversationLiveVoiceAction: Equatable, Sendable {
    case start
    case retry
    case mute
    case unmute
    case end
}

struct ConversationLiveVoiceInputs: Equatable, Sendable {
    let presentation: LiveVoicePresentation
    let connectionIsReady: Bool
    let hasTask: Bool
    let isSwitchingThread: Bool
    let isSubmittingInput: Bool
    let isTurnActive: Bool
}

struct ConversationLiveVoiceControl: Equatable, Sendable {
    let action: ConversationLiveVoiceAction
    let label: String
    let systemImage: String
    let isEnabled: Bool
    let help: String
}

enum ConversationLiveVoiceControlPolicy {
    static func microphone(
        for inputs: ConversationLiveVoiceInputs
    ) -> ConversationLiveVoiceControl
    static func activeControls(
        for inputs: ConversationLiveVoiceInputs
    ) -> [ConversationLiveVoiceControl]
}

struct LiveVoiceCaptionAnnouncement: Equatable, Sendable {
    let role: RealtimeTranscriptRole
    let text: String
}

struct LiveVoiceCaptionAnnouncementTracker {
    mutating func newAnnouncements(
        in presentation: LiveVoicePresentation
    ) -> [LiveVoiceCaptionAnnouncement]
}
```

Add `voiceBlocksTyping: Bool` to `ConversationComposerInputs`.

- [ ] **Step 1: Add failing pure control-policy tests**

Table-drive every state:

| State | Microphone | Active controls |
|---|---|---|
| unavailable | disabled, exact reason in help | none |
| idle + eligible | Start Voice | none |
| idle + no task/active turn/switch/submission | disabled, contextual help | none |
| requesting permission | End Voice | End Voice |
| connecting | End Voice | End Voice |
| listening/speaking unmuted | Mute | Mute, End Voice |
| listening/speaking muted | Unmute | Unmute, End Voice |
| stopping | disabled Stopping | disabled |
| failed + retry allowed + otherwise eligible | Retry Voice | Retry Voice |
| failed + retry allowed + no task/active turn/switch/submission | disabled, contextual help | disabled Retry |
| failed + reconnect required | disabled, reconnect help | none |

Assert there is no status-menu-style Start action hidden in this policy and no
action maps to ordinary stop/interrupt.

- [ ] **Step 2: Add failing composer and caption-view tests**

Assert `ConversationComposerInputs.availability` is unavailable with
"End Live Voice to type." for every `presentation.blocksTyping` state.
Unavailable/idle/failed voice keeps ordinary composer rules.

At view/controller level assert:

- idle composer contains mic next to Send;
- active voice replaces the text editor with latest role-labelled captions and
  Mute/Unmute + End;
- captions label user as "You" and assistant as "Desktop Pet";
- truncation is visible as truncated, never presented as complete;
- stopping controls are disabled;
- safe failure shows Retry while reconnect-required failure does not;
- collapsing, panel focus loss, and app deactivation do not End voice;
- active controls remain keyboard reachable with meaningful labels/help;
- Reduced Motion adds no waveform, pulse, or high-frequency decorative
  animation.

Update the three direct `ConversationSurfaceView` constructions in
`ConversationSurfaceModelTests.swift` to pass the same
`session.liveVoice` instance. Do not create a second coordinator merely to
satisfy the view initializer.

- [ ] **Step 3: Add failing final-only accessibility tests**

Feed delta, repeated delta publication, final user, and final assistant
captions. Assert only new final revisions are returned:

```swift
[
    LiveVoiceCaptionAnnouncement(role: .user, text: "What changed?"),
    LiveVoiceCaptionAnnouncement(role: .assistant, text: "I updated the parser."),
]
```

Add:

```swift
static func notification(
    for voiceCaption: LiveVoiceCaptionAnnouncement
) -> String
```

with exact short forms:

```text
You said: What changed?
Desktop Pet said: I updated the parser.
```

Retain the existing 512-byte long-reply summary budget with role-correct long
caption summaries. Never announce each delta or mute/peer churn.

- [ ] **Step 4: Run UI policy tests and verify failure**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationLiveVoiceControlsTests \
  -only-testing:DesktopPetTests/ConversationComposerTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests \
  -only-testing:DesktopPetTests/ConversationAccessibilityTests \
  -only-testing:DesktopPetTests/ConversationPanelTests
```

Expected: FAIL because the voice projection and controls are absent.

- [ ] **Step 5: Implement the pure policy and independent observation**

`ConversationSurfaceView` receives both:

```swift
@ObservedObject var session: PetSession
@ObservedObject var liveVoice: LiveVoiceCoordinator
```

Do not rely on `session.objectWillChange`; publications from a nested
coordinator do not automatically invalidate a view observing only the session.
`ConversationPanelController` also subscribes directly to
`session.liveVoice.$presentation`, without the existing 250 ms ordinary
presentation throttle. The coordinator already bounds caption publication to
100 ms.

Buttons call only:

```swift
session.startVoice()
session.toggleVoiceMute()
session.endVoice()
```

Retry is another explicit `startVoice` and is offered only when the coordinator
reports known remote closure.

- [ ] **Step 6: Render bounded ephemeral captions without history projection**

Build caption rows directly from `LiveVoicePresentation`. Do not create
`ConversationDisplayMessage`, modify `ConversationSurfaceModel.messages`, or
feed captions through response animation/history. Refit the panel when
presentation/caption revision changes.

Final captions go through the dedicated role-aware tracker and announcer.
VoiceOver receives final user/assistant captions only, never deltas. Existing
normal reply accessibility behavior remains unchanged.

- [ ] **Step 7: Add experimental availability and privacy disclosure to settings**

In `PetRootView` task content, show:

- current Live Voice availability/reason;
- "Experimental — requires exact Codex 0.145.0";
- "Desktop Pet keeps live captions and media in memory only";
- "Stock Codex 0.145.0 may write SDP, transcripts, and realtime payloads to its
  Codex-managed SQLite diagnostic log";
- "Delegated Codex turns keep the selected thread's normal persistence and
  approval behavior."

Do not claim end-to-end no-disk behavior. This informational content contains
no captured caption, path, session ID, or database manipulation control.

- [ ] **Step 8: Run conversation and layout suites**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/ConversationLiveVoiceControlsTests \
  -only-testing:DesktopPetTests/ConversationComposerTests \
  -only-testing:DesktopPetTests/ConversationSurfaceModelTests \
  -only-testing:DesktopPetTests/ConversationAccessibilityTests \
  -only-testing:DesktopPetTests/ConversationPanelTests \
  -only-testing:DesktopPetTests/PetPanelLayoutTests
```

Expected: PASS; voice updates at the coordinator cadence, final captions alone
announce, and collapse does not stop capture.

- [ ] **Step 9: Commit the conversation experience**

```bash
git add DesktopPet/Conversation/ConversationLiveVoiceControls.swift \
  DesktopPet/Conversation/ConversationComposer.swift \
  DesktopPet/Conversation/ConversationSurfaceView.swift \
  DesktopPet/Conversation/ConversationPanelController.swift \
  DesktopPet/Conversation/ConversationAccessibility.swift \
  DesktopPet/UI/PetRootView.swift \
  DesktopPetTests/ConversationLiveVoiceControlsTests.swift \
  DesktopPetTests/ConversationComposerTests.swift \
  DesktopPetTests/ConversationPanelTests.swift \
  DesktopPetTests/ConversationSurfaceModelTests.swift \
  DesktopPetTests/ConversationAccessibilityTests.swift \
  DesktopPetTests/PetPanelLayoutTests.swift
git commit -m "feat: add accessible live voice controls"
```

---

### Task 12: Always-live media mount, status controls, lifecycle, and character semantics

**Files:**
- Modify: `DesktopPet/Character/CharacterPanel.swift`
- Modify: `DesktopPet/Character/CharacterInteraction.swift`
- Modify: `DesktopPet/Character/CharacterCoordinator.swift`
- Modify: `DesktopPet/Character/CharacterStateAdapter.swift`
- Modify: `DesktopPet/DesktopPetApp.swift`
- Create: `DesktopPetTests/CharacterPanelTests.swift`
- Create: `DesktopPetTests/DesktopPetAppTests.swift`
- Modify: `DesktopPetTests/CharacterInteractionTests.swift`
- Modify: `DesktopPetTests/CharacterStateAdapterTests.swift`
- Modify: `DesktopPetTests/CharacterProtocolTests.swift`

**Interfaces:**

Dynamic native commands:

```swift
enum CharacterMenuCommand: Equatable, Sendable {
    case openPanel
    case muteVoice
    case unmuteVoice
    case endVoice
    case quit
}

enum CharacterStatusMenuPolicy {
    static func commands(for state: LiveVoiceState) -> [CharacterMenuCommand]
}
```

Lifecycle mapping:

```swift
enum LiveVoiceLifecyclePolicy {
    static func endReason(
        forWorkspaceNotification name: Notification.Name
    ) -> LiveVoiceEndReason?
}
```

Character adapter signatures gain a semantic input:

```swift
func hydrate(
    presentation: PetPresentationState,
    liveAssistantSpeaking: Bool,
    configuration: CharacterSnapshotConfiguration
)

func update(
    presentation: PetPresentationState,
    liveAssistantSpeaking: Bool,
    configuration: CharacterSnapshotConfiguration
)
```

- [ ] **Step 1: Add failing always-live mount tests**

Make `CharacterPanel` conform to `VoiceMediaViewMounting`. Test:

- mounting places one one-point transparent media view inside the panel content
  hierarchy below `interactionOverlay`;
- it remains mounted when the renderer is replaced, conversation collapses, or
  settings close;
- it has fixed one-point trailing/bottom constraints, cannot receive hit
  testing, and is accessibility-hidden;
- a second mount replaces/unmounts the first by identity;
- unmount is idempotent;
- panel teardown removes it.

The mount retains the view only; it never owns the coordinator/host.

- [ ] **Step 2: Add failing native status-menu policy tests**

Assert exact commands:

```swift
idle/unavailable/failed:
    [.openPanel, .quit]
requestingPermission/connecting:
    [.openPanel, .endVoice, .quit]
listening/speaking unmuted:
    [.openPanel, .muteVoice, .endVoice, .quit]
listening/speaking muted:
    [.openPanel, .unmuteVoice, .endVoice, .quit]
stopping:
    [.openPanel, .endVoice, .quit] // End item rendered disabled
```

There is deliberately no Start Voice status command. Assert menu actions call
session mute/end only and never ordinary `stop`/`interrupt`.

- [ ] **Step 3: Add failing character speaking truth table**

Table-drive ordinary streaming and live assistant speaking:

| Ordinary streaming | Voice assistant speaking | Snapshot `isStreaming` |
|---|---|---|
| false | false | false |
| true | false | true |
| false | true | true |
| true | true | true |

Assert voice speaking applies immediately and uses the coordinator's own 300 ms
tail rather than the adapter's ordinary 700 ms response-delta debounce.
Listening, muted, failed, and idle do not set streaming. Voice does not affect
task/turn terminal events, context epoch, active tool count, dance mode, or
render frequency while merely listening.

Keep `CharacterProtocol.version == 3` and assert encoded snapshots/events have
no audio, SDP, caption, voice state, thread ID, or realtime session ID keys.

- [ ] **Step 4: Add failing sleep/lock/termination-order tests**

Map:

```swift
NSWorkspace.willSleepNotification -> .systemSleep
NSWorkspace.sessionDidResignActiveNotification -> .sessionLock
```

Return nil for wake, session-become-active/unlock, ordinary
`NSApplication.didResignActiveNotification`, `screensDidSleepNotification`,
screen parameter changes, and occlusion. Screen sleep is not system sleep;
assert it does not stop voice, and assert wake/unlock never starts voice.

Extract a tiny testable termination sequence:

```swift
enum DesktopPetTerminationSequence {
    @MainActor
    static func run(
        shutdownSession: @escaping @MainActor () async -> Void,
        disposeUI: @escaping @MainActor () -> Void
    ) async
}
```

An action log must equal `["session-shutdown", "ui-dispose"]`. This preserves
the live media mount until local WebKit release and service disconnect finish.

- [ ] **Step 5: Run focused tests and verify failure**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CharacterPanelTests \
  -only-testing:DesktopPetTests/CharacterInteractionTests \
  -only-testing:DesktopPetTests/CharacterStateAdapterTests \
  -only-testing:DesktopPetTests/CharacterProtocolTests \
  -only-testing:DesktopPetTests/DesktopPetAppTests
```

Expected: FAIL because mount, status, semantic voice input, and lifecycle
sequencing are absent.

- [ ] **Step 6: Install the production media mount**

After `CharacterPanel` exists in `configureShell`:

```swift
session.liveVoice.installMediaMount(characterPanel)
```

On coordinator disposal, clear the weak mount only after session shutdown has
disposed any host. The voice host view sits below the interaction overlay, so
it cannot intercept character clicks/drags and survives renderer recovery.

- [ ] **Step 7: Build the menu on demand**

Set `CharacterCoordinator` as `NSMenuDelegate` and implement
`menuNeedsUpdate(_:)` by querying the current `session.liveVoice.state`.
Do not rebuild menus for every 100 ms caption publication. Render stopping End
disabled. Mute/Unmute/End selectors call synchronous session voice methods.
Collapse alone changes no voice state.

- [ ] **Step 8: Combine speaking only at the semantic adapter boundary**

Keep the existing ordinary streaming debounce state. Add
`liveAssistantSpeaking` to `SnapshotContent`, and publish:

```swift
isStreaming: ordinaryIsStreaming || liveAssistantSpeaking
```

`CharacterCoordinator` subscribes directly to
`session.liveVoice.$presentation` and calls the adapter with only
`presentation.assistantIsSpeaking`; no caption or voice identifier crosses the
character bridge.

- [ ] **Step 9: Stop on real sleep/lock and fix quit ordering**

Observe `willSleepNotification` and `sessionDidResignActiveNotification`. Call
`session.stopVoiceForLifecycle(reason)` synchronously. Keep existing render
and screen sleep/wake behavior separate.

In `applicationShouldTerminate`, do not dispose `CharacterCoordinator` before
session shutdown. Run:

```swift
await DesktopPetTerminationSequence.run(
    shutdownSession: { await self.session.shutdown() },
    disposeUI: {
        self.characterCoordinator?.dispose()
        self.characterCoordinator = nil
    }
)
sender.reply(toApplicationShouldTerminate: true)
```

- [ ] **Step 10: Run character, lifecycle, and conversation-collapse suites**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CharacterPanelTests \
  -only-testing:DesktopPetTests/CharacterInteractionTests \
  -only-testing:DesktopPetTests/CharacterStateAdapterTests \
  -only-testing:DesktopPetTests/CharacterProtocolTests \
  -only-testing:DesktopPetTests/DesktopPetAppTests \
  -only-testing:DesktopPetTests/ConversationPanelTests
```

Expected: PASS; media stays mounted across collapse, status controls remain
available, lock/sleep End voice, and character protocol remains v3.

- [ ] **Step 11: Commit lifecycle and character integration**

```bash
git add DesktopPet/Character/CharacterPanel.swift \
  DesktopPet/Character/CharacterInteraction.swift \
  DesktopPet/Character/CharacterCoordinator.swift \
  DesktopPet/Character/CharacterStateAdapter.swift \
  DesktopPet/DesktopPetApp.swift \
  DesktopPetTests/CharacterPanelTests.swift \
  DesktopPetTests/DesktopPetAppTests.swift \
  DesktopPetTests/CharacterInteractionTests.swift \
  DesktopPetTests/CharacterStateAdapterTests.swift \
  DesktopPetTests/CharacterProtocolTests.swift
git commit -m "feat: integrate voice lifecycle and character state"
```

---

### Task 13: Scripted app-server integration and text-survival matrix

**Files:**
- Create: `DesktopPetTests/Support/ScriptedRPCTransport.swift`
- Create: `DesktopPetTests/LiveVoiceIntegrationTests.swift`
- Modify: `DesktopPetTests/CodexAppServerTests.swift`
- Modify: `DesktopPetTests/PetSessionTests.swift`
- Modify: `DesktopPetTests/LiveVoiceCoordinatorTests.swift` (only for a reproduced integration finding)
- Modify: `DesktopPet/Bridge/CodexAppServer.swift` (only for a reproduced integration finding)
- Modify: `DesktopPet/Session/PetSession.swift` (only for a reproduced integration finding)
- Modify: `DesktopPet/Voice/LiveVoiceCoordinator.swift` (only for a reproduced integration finding)

**Interfaces:**

`ScriptedRPCTransport` implements the production `RPCTransport` contract, gives
tests an ordered outgoing stream, and permits ordered inbound messages:

```swift
actor ScriptedRPCTransport: RPCTransport {
    nonisolated let outgoing: AsyncStream<RPCMessage>

    init(startInfo: RPCTransportStartInfo)

    func start(
        eventHandler: @escaping @Sendable (RPCTransportEvent) async -> Void
    ) async throws -> RPCTransportStartInfo
    func send(_ data: Data) async throws
    func stop() async

    func receive(_ message: RPCMessage) async throws
    func terminate(exitCode: Int32, stderr: String) async
}
```

It stores no decoded SDP/transcript beyond the bounded message currently being
delivered and has no logging.

- [ ] **Step 1: Build a real bridge/session integration fixture**

Compose:

```text
ScriptedRPCTransport
    -> real CodexAppServer
    -> real PetSession
    -> real LiveVoiceCoordinator
    -> fake VoiceMediaHost
```

The fixture completes an exact `0.145.0` realtime-capable handshake, starts one
thread, and exposes helpers for request IDs without sleeping. It must assert
initialize contains the exact output-audio opt-out before any voice scenario.

- [ ] **Step 2: Add the asynchronous success-shape test**

Script:

1. Start Voice and resolve fake capture/offer.
2. Observe exact `thread/realtime/start`.
3. Emit `started` before returning `{}`.
4. Return `{}`.
5. Emit bounded SDP and complete fake answer.
6. Emit peer connected.
7. Emit user/assistant deltas and finals.
8. Emit an ordinary delegated turn and native approval.
9. End Voice; observe exact stop.
10. Emit `transport_closed`, then `requested`.

Assert:

- start acceptance alone did not activate;
- all startup facts were required;
- caption state is bounded/ephemeral;
- delegated turn/approval used existing session authority;
- only requested released normal restart;
- start preceded stop on the wire;
- no output-audio delta was requested or reduced.

Repeat one ordering with response after SDP/peer to prove ordering independence.

- [ ] **Step 3: Add voice-invalid/no-deadlock integration tests**

Send an oversized/malformed recognized realtime notification. Assert:

- coordinator gets one voice protocol failure;
- app-server remains connected;
- event callback returns before fake local stop/remote stop completes;
- the stop response queued behind that event is processed;
- a subsequent ordinary `model/list` and `turn/start` succeeds.

Send malformed ordinary `turn/started` separately and assert existing
connection-fatal behavior remains.

- [ ] **Step 4: Add the voice-local failure/text smoke matrix**

Table-drive these voice outcomes:

```text
unavailable version
permission denial
offer/ICE timeout
invalid remote SDP
answer failure
peer failure
WebKit process termination
call_id_not_found realtime error
requested close
error/null/unknown close
remote-state-unknown timeout
```

After each outcome, exercise the text operations allowed by its current state:

- pet-owned send, steer, and ordinary stop;
- native approval response;
- new/resumed thread selection;
- reconnect.

For remote-state-unknown, first assert voice retry is blocked while text works,
then reconnect and assert the unknown gate clears without auto-starting voice.

- [ ] **Step 5: Add privacy-projection assertions**

After a session containing offer/answer SDP, long captions, a realtime session
ID, an error, and delegated work, inspect all Desktop Pet-owned projections:

- encoded `PetPreferences`;
- `composerText`;
- `responseText`;
- `recentThreads`;
- `ConversationSurfaceModel.messages`;
- `CharacterSnapshot` JSON;
- displayed/process errors.

Assert none contains the SDP, ephemeral captions, realtime ID, raw
`oai-events`, or output-audio data. The ordinary delegated turn may appear only
through the existing normal Codex thread/activity/request path.

- [ ] **Step 6: Run integration tests and verify initial failure**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceIntegrationTests
```

Expected on first run: FAIL until fixture-specific races and projections are
fully connected; no real network or microphone is used.

- [ ] **Step 7: Complete only integration fixes that preserve component contracts**

Fix wiring/routing defects in the owning production file. Do not add
scenario-specific flags, delays, retries, or special cases to satisfy the
script. Any race fix must be expressed through the existing generation,
milestone, bounded event, request-order, or close-barrier model and receive a
focused component regression test.

- [ ] **Step 8: Run integration and focused regression suites**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/LiveVoiceIntegrationTests \
  -only-testing:DesktopPetTests/CodexAppServerTests \
  -only-testing:DesktopPetTests/PetSessionTests \
  -only-testing:DesktopPetTests/LiveVoiceCoordinatorTests
```

Expected: PASS; voice-specific faults do not degrade the ordinary text bridge.

- [ ] **Step 9: Commit the integration contract**

```bash
git add DesktopPetTests/Support/ScriptedRPCTransport.swift \
  DesktopPetTests/LiveVoiceIntegrationTests.swift \
  DesktopPetTests/CodexAppServerTests.swift \
  DesktopPetTests/PetSessionTests.swift \
  DesktopPetTests/LiveVoiceCoordinatorTests.swift \
  DesktopPet/Bridge/CodexAppServer.swift \
  DesktopPet/Session/PetSession.swift \
  DesktopPet/Voice/LiveVoiceCoordinator.swift
git commit -m "test: cover live voice integration lifecycle"
```

---

### Task 14: Build configuration, privacy documentation, and release gates

**Files:**
- Modify: `DesktopPet.xcodeproj/project.pbxproj`
- Modify: `README.md`
- Create: `docs/live-voice-release-checklist.md`
- Create: `DesktopPetTests/VoiceBuildConfigurationTests.swift`
- Modify: `DesktopPetTests/VoiceWebViewHostTests.swift`

**Interfaces and exact configuration:**

Both app target configurations set:

```text
INFOPLIST_KEY_NSMicrophoneUsageDescription = "Desktop Pet uses your microphone only during a Live Voice session you start."
```

Current signing posture remains:

```text
ENABLE_APP_SANDBOX = NO
```

Do not add an audio-input entitlement while App Sandbox and Hardened Runtime
audio-input enforcement remain disabled. Document
`com.apple.security.device.audio-input` as a mandatory future distribution
change if either enforcement boundary is enabled.

- [ ] **Step 1: Add failing source and built-bundle configuration tests**

`VoiceBuildConfigurationTests.swift` reads the project file and asserts the
exact microphone description occurs in both DesktopPet Debug and Release build
settings, current app sandbox remains explicitly disabled, Hardened Runtime is
not enabled, and no misleading camera usage text/audio entitlement is
introduced.

Using the test-host app bundle, assert:

```swift
let bundle = Bundle(for: VoiceWebViewHost.self)
XCTAssertEqual(
    bundle.object(
        forInfoDictionaryKey: "NSMicrophoneUsageDescription"
    ) as? String,
    "Desktop Pet uses your microphone only during a Live Voice session you start."
)
XCTAssertNotNil(
    bundle.url(
        forResource: "voice",
        withExtension: "html",
        subdirectory: "Voice"
    )
)
```

Assert all three Voice files are regular nonsymlink files in the same exact
built directory, their total inventory is exactly three, HTML CSP is present,
and `voice-page.mjs` imports only `./voice-runtime.mjs`.

- [ ] **Step 2: Run configuration tests and verify the missing usage text fails**

Run:

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/VoiceBuildConfigurationTests \
  -only-testing:DesktopPetTests/VoiceWebViewHostTests
```

Expected: FAIL until generated Info.plist settings and exact resources are in
the built test-host app.

- [ ] **Step 3: Add the generated Info.plist key to Debug and Release**

Modify only the two DesktopPet app target build configurations. Do not add the
usage key to the test bundle as a substitute, and do not replace generated
Info.plist behavior with a hand-maintained plist.

- [ ] **Step 4: Build and inspect both app configurations**

Run:

```bash
voice_build_root=$(mktemp -d)
xcodebuild build -project DesktopPet.xcodeproj -scheme DesktopPet \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$voice_build_root/Debug" CODE_SIGNING_ALLOWED=NO
xcodebuild build -project DesktopPet.xcodeproj -scheme DesktopPet \
  -configuration Release -destination 'platform=macOS' \
  -derivedDataPath "$voice_build_root/Release" CODE_SIGNING_ALLOWED=NO

debug_app="$voice_build_root/Debug/Build/Products/Debug/DesktopPet.app"
release_app="$voice_build_root/Release/Build/Products/Release/DesktopPet.app"

plutil -extract NSMicrophoneUsageDescription raw \
  "$debug_app/Contents/Info.plist"
plutil -extract NSMicrophoneUsageDescription raw \
  "$release_app/Contents/Info.plist"

test -f "$debug_app/Contents/Resources/Voice/voice.html"
test -f "$debug_app/Contents/Resources/Voice/voice-runtime.mjs"
test -f "$debug_app/Contents/Resources/Voice/voice-page.mjs"
test -f "$release_app/Contents/Resources/Voice/voice.html"
test -f "$release_app/Contents/Resources/Voice/voice-runtime.mjs"
test -f "$release_app/Contents/Resources/Voice/voice-page.mjs"
```

Expected: both extracted values equal the exact sentence and all six file
checks pass.

- [ ] **Step 5: Update README runtime and architecture documentation**

Replace the runtime requirement with authenticated exact stable Codex
`0.145.0`. Document:

- bounded `codex --version` preflight;
- exact flagged vs unflagged launch behavior;
- exact experimental initialize capability/opt-out;
- one app-server for text and voice;
- WebRTC media vs JSONL signaling;
- existing Codex/ChatGPT login owns call creation; Desktop Pet never requests,
  reads, or stores a provider API key;
- explicit Start, mute-at-track, End, no automatic restart;
- delegated ordinary turns and native approvals;
- text fallback on mismatch/failure;
- `flushTranscriptTailOnSessionEnd` omission and possible unfinished-tail
  discard;
- configured V2-only voice or nonconversational realtime mode can fail
  asynchronously;
- `call_id_not_found` is a known upstream backend/auth failure;
- Desktop Pet does not persist/log media, SDP, captions, or realtime IDs;
- stock Codex `0.145.0` independently may persist SDP, transcript, and output
  payloads in its SQLite diagnostic log despite `RUST_LOG=warn`;
- strict no-local-persistence requires an audited upstream redaction/disable
  mechanism, not Desktop Pet deleting shared Codex database rows;
- future sandbox/hardened distribution needs
  `com.apple.security.device.audio-input`.

Remove the old statement that no version preflight exists. Do not make an
absolute no-disk claim.

Link these pinned sources so the disclosure remains auditable:

```text
https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/app-server/README.md#L898-L970
https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/codex-api/src/endpoint/realtime_websocket/methods.rs#L476-L525
https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/codex-api/src/endpoint/realtime_call.rs#L129-L136
https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/app-server/src/lib.rs#L564-L643
https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/state/src/log_db.rs#L53-L62
https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/state/src/log_db.rs#L203-L248
https://github.com/openai/codex/issues/35094
```

- [ ] **Step 6: Write the manual release checklist**

`docs/live-voice-release-checklist.md` begins with hard gates:

```text
Runtime reports exact: codex-cli 0.145.0
Experimental privacy disclosure accepted for this release
Built Debug and Release apps contain usage text and exact Voice resources
All automated gates pass
```

Then cover:

- built-in mic/speaker, wired headset, and Bluetooth when available;
- permission allow, denial, System Settings recovery, and no second grant from
  one click;
- microphone-only capture and manual confirmation that the local page cannot
  initiate camera/display capture;
- listening, speaking, mute/unmute, barge-in, acoustic echo cancellation;
- End during permission, every connecting milestone, active speech, and
  stopping;
- network loss and the upstream `call_id_not_found` path;
- thread/folder change, reconnect, system sleep, lock/unlock, and quit in every
  voice phase; screen sleep alone leaves voice running;
- collapse with status-menu Mute/Unmute and End still available;
- delegated work status and native approval without pet-owned transcript/tool
  leakage;
- unfinished utterance End produces no client-synthesized tail;
- read-only observation of representative Codex SQLite log growth and
  confirmation that disclosure remains accurate; never mutate/delete the
  shared database;
- Instruments checks for leaked WebViews, media tracks, peers, data channels,
  tasks, and excessive idle energy;
- no automatic voice restart on wake, reconnect, or failure.

Record the exact Codex version, macOS version, input/output routes, and whether
the backend path was usable. A fake-server pass is not evidence of live WebRTC.

- [ ] **Step 7: Run all automated gates**

Run:

```bash
node --test VoiceTests/voice-runtime.test.mjs

xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO

cd Character
npm run check
```

Expected: all Node, Swift, JavaScript/TypeScript, production resource, and
character gates PASS.

Return to the repository root and verify source documentation/version drift:

```bash
rg -n "0\\.144\\.4" README.md DesktopPet
rg -n "thread/realtime/outputAudio/delta" \
  DesktopPet README.md docs/live-voice-release-checklist.md
rg -n "NSMicrophoneUsageDescription" \
  DesktopPet.xcodeproj/project.pbxproj
```

Expected: the first command has no matches; the second shows the exact
initialize opt-out/documentation only; the third shows both app
configurations.

- [ ] **Step 8: Commit configuration and disclosure**

```bash
git add DesktopPet.xcodeproj/project.pbxproj \
  README.md \
  docs/live-voice-release-checklist.md \
  DesktopPetTests/VoiceBuildConfigurationTests.swift \
  DesktopPetTests/VoiceWebViewHostTests.swift
git commit -m "docs: configure and disclose experimental live voice"
```

---

### Task 15: Final verification and independent review

**Files:**
- Review all files changed by Tasks 1–14.
- Modify only files required by a reproduced verification/review finding.

**Interfaces:**
- Introduces no new interface. Review fixes must preserve the approved public
  seams and add a focused regression at the owning layer.

- [ ] **Step 1: Invoke the completion-verification skill**

Use `superpowers:verification-before-completion`. Re-run, from a clean command
prompt, the exact full automated gates from Task 14 and inspect their fresh
exit status/output before making any completion claim.

- [ ] **Step 2: Inspect the complete diff for architectural leakage**

Run:

```bash
git status --short
git diff --check
git diff --stat master...HEAD
git diff master...HEAD -- DesktopPet DesktopPetTests VoiceResources VoiceTests \
  README.md docs DesktopPet.xcodeproj/project.pbxproj
```

Verify:

- one app-server and one selected thread;
- no second transcript/history/database;
- no raw SDP/caption/audio/session ID logging or persistence;
- no character protocol bump or sensitive character payload;
- no camera/display/file/navigation permission expansion;
- no automatic retry/restart;
- no ordinary timeout behavior regression;
- no realtime handler await/deadlock;
- no path that returns idle before local capture `.none`;
- no peer/channel close before the explicit remote barrier/deadline;
- no End-to-`turn/interrupt` coupling;
- no newer-version compatibility inference.

- [ ] **Step 3: Invoke independent code review**

Use `superpowers:requesting-code-review` with the approved design and this plan.
Require the reviewer to check protocol exactness, cancellation/write ordering,
WebKit permission/document policy, local-vs-remote teardown split, close-reason
precedence, delegated-turn privacy, accessibility, and stock Codex logging
disclosure.

- [ ] **Step 4: Reproduce and fix every actionable finding test-first**

For each accepted finding, first add or tighten the smallest focused regression
test, run it to observe failure, make the owning generic fix, and rerun focused
plus full gates. Do not add per-scenario sleeps, retries, or bypass flags.

- [ ] **Step 5: Commit review fixes, if any**

Stage exact changed files and use:

```bash
git commit -m "fix: address live voice review findings"
```

If review requires no code change, do not create an empty commit.

- [ ] **Step 6: Record release readiness honestly**

Automated completion means the implementation is build/test ready. Shipping
readiness additionally requires the real-device exact-`0.145.0` checklist.
If the development machine still reports `0.144.4`, report manual live WebRTC
validation as pending rather than weakening the gate or claiming success.
