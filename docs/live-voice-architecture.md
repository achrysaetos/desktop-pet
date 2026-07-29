# Live Voice Architecture

Status: approved for surgical cleanup on 2026-07-29

## Goal

Provide live voice for the selected Codex thread through the exact Codex
0.145.0 V3 realtime protocol with the smallest maintainable implementation
that preserves the approved call, privacy, caption, accessibility, text-mode,
and teardown behavior.

This cleanup fixes the two known P1 lifecycle defects, adopts one
session-owned lifecycle and direct resource packaging, then removes
implementation-history documentation and tests that pin private machinery.
It does not broaden the feature or address unrelated P2 work.

## Constraints

- Support only the exact stable Codex 0.145.0 V3 realtime protocol.
- Preserve ordinary text fallback whenever live voice is unavailable.
- Add no media, networking, state-machine, build, or testing dependency.
- Keep raw audio out of Desktop Pet native state and JSONL.
- Keep SDP, captions, realtime identifiers, and voice errors out of Desktop
  Pet persistence and logging.
- Preserve the versioned first-use disclosure about stock Codex SQLite
  retention.
- Preserve Start, Retry, Mute, Unmute, End, captions, final-only
  accessibility announcements, status-menu control, and semantic character
  speaking projection.
- Preserve the existing exact-version probe and launch identity checks.
- Keep the current app-server FIFO writer and ordered event-delivery behavior
  in this pass.
- Keep startup-timeout, speaking-tail, optional-field compatibility,
  distribution signing, and other P2 work out of scope.

## Considered Approaches

### Patch the current coordinator

Adding more booleans and task fences would be the smallest immediate diff, but
would preserve the fragmented start, stop, barrier, and task-owner model that
created the admission race. Rejected.

### Replace the coordinator with the competing implementation

This would quickly reduce line count, but would also import its WebView
retention, peer-close ordering, requested-close admission, privacy, caption,
and accessibility regressions. Rejected.

### Establish the admission contract, then consolidate ownership

First make start admission and its connection epoch explicit at the app-server
boundary. Then replace only the coordinator's internal ownership with one
session lifecycle while preserving its public presentation and host
boundaries. Finally simplify packaging and prune historical artifacts.

This staged transplant is selected because every boundary can be reviewed and
tested independently.

## Data Flow

1. `PetSession` authorizes Start for the selected thread after disclosure
   acceptance.
2. `VoiceWebViewHost` requests microphone access and creates a WebRTC offer.
3. `CodexAppServer.openRealtime` admits the exact V3 start write and returns a
   remote-session handle bound to that connection epoch and thread.
4. The coordinator waits for the start response, validates the started
   notification, applies the answer SDP, and waits for the peer connection.
5. The WebView runtime captures local audio, plays remote audio, discards data
   channel payloads, and exposes track mute.
6. End releases local media, orders Stop behind the admitted Start, observes a
   terminal close or deadline, and then disposes the peer and WebView.

No second app-server, thread model, transcript store, or native WebRTC
dependency is introduced.

## Remote Admission Contract

`LiveVoiceRemoteServing` exposes one operation:

```swift
protocol LiveVoiceRemoteServing: Sendable {
    func openRealtime(
        threadID: String,
        offerSDP: String
    ) async throws -> any LiveVoiceRemoteSession
}
```

The returned handle exposes:

```swift
protocol LiveVoiceRemoteSession: Sendable {
    func waitUntilStarted() async throws
    func admitStop() async throws
}
```

`openRealtime` returns only after the Start write is admitted to the active
transport. The handle retains the Start request result, thread identifier, and
connection epoch. `waitUntilStarted` validates the empty Start response.
`admitStop` writes Stop only through the captured epoch and returns after that
write is admitted.

An End received while Start admission is suspended retains and awaits that
admission. If Start is admitted, exactly one matching Stop follows it. If
Start is proved unsent, no Stop is required. Cancellation never infers wire
ordering.

## Session Ownership

`LiveVoiceCoordinator` preserves its public API and
`LiveVoicePresentation`, but one main-actor `Session` owns:

- generation and selected thread identifier;
- disposable media host;
- remote admission task and epoch-bound handle;
- startup milestones;
- caption accumulators and speaking tail;
- pending mute operation;
- retained terminal and local-release failures;
- reset availability;
- one local-release task;
- one remote-settlement deadline; and
- one idempotent teardown task.

Remote ownership is an explicit phase:

```swift
enum RemotePhase {
    case none
    case admitting(Task<Result<any LiveVoiceRemoteSession, any Error>, Never>)
    case admitted(any LiveVoiceRemoteSession)
    case stopping(any LiveVoiceRemoteSession)
    case settled
    case uncertain
}
```

The phase becomes `stopping` synchronously before `admitStop` suspends.
Therefore a causally valid close notification cannot overtake the local stop
intent. An old handle cannot target a replacement app-server connection.

The session replaces `StartupContext`, `RemoteTeardownContext`,
`HostTeardown`, generic task-owner tokens, three teardown barriers, and the
associated clearing helpers. Generation checks remain only at media and
app-server callback boundaries.

## Startup

The existing four remote/media milestones remain:

- accepted Start response;
- validated V3 started notification;
- applied answer SDP; and
- connected peer.

Capture start remains the trigger for the existing negotiation deadline. This
pass does not add an absolute pre-capture deadline because that is separate P2
policy work involving user-controlled macOS permission timing.

The call becomes listening only when all milestones are complete. Voice never
restarts automatically after failure, reconnect, wake, or selection change.

## Teardown

Teardown is idempotent and ordered:

1. Publish stopping, invalidate active callbacks, and cancel presentation-only
   work.
2. Call and await `stopLocalMedia`.
3. Await pending remote Start admission when necessary.
4. Change remote phase to `stopping` before awaiting `admitStop`.
5. Start the full remote-settlement deadline.
6. Treat `closed(requested)` and `closed(transport_closed)` as successful only
   after the owned stop intent is established.
7. Treat connection reset as settlement.
8. Treat deadline expiry as remote uncertainty requiring reconnect.
9. Close the peer transport and dispose the WebView.
10. Publish idle, retained failure, replacement availability, or
    reconnect-required failure and release the session.

Local-release failure forces WebView destruction but does not prevent the
matching remote Stop. A remote close received before owned stop intent remains
an abnormal terminal event and follows the existing reconnect fence.

The remote deadline begins after local release and stop intent, so WebKit
cleanup cannot consume its two-second budget.

## Media Host

The existing split host operations remain:

- `stopLocalMedia()` releases tracks and verifies capture release;
- `closeTransport()` closes the peer/data channel with a bounded operation;
- `dispose()` removes handlers, navigation authority, and the WebView.

The callback-based JavaScript wrapper remains because a suspended JavaScript
promise must not retain the WebView. Cleanup continues to use the public
`setMicrophoneCaptureState` API, a nonpersistent data store, one-shot
main-frame microphone permission, exact content-world and document checks,
structured SDP arguments, bounded bridge messages, and forced destruction
after local-release failure.

## Resource Packaging

The application bundles exactly two canonical files:

- `VoiceResources/Voice/voice.html`
- `VoiceResources/Voice/voice-runtime.mjs`

The runtime remains directly importable by Node tests and bootstraps itself
when loaded by the static HTML page. Xcode copies both files directly.

The HTML generator, page source module, committed generated copy workflow, and
mandatory Xcode Node phase are removed. Node remains a test dependency, not an
application-build dependency.

Resource validation retains:

- an exact two-file inventory;
- regular-file and symlink rejection;
- a restrictive static CSP;
- local-file-only navigation;
- production WebKit bootstrap coverage; and
- bundled-resource verification in the repository gate.

## Tests

All existing behavioral tests remain during the admission and coordinator
changes. Pruning occurs only after the replacement architecture passes the
complete gate.

Retained contract coverage includes:

- exact V3 request and notification mapping;
- Start-before-Stop admission under suspended and canceled work;
- connection-epoch isolation;
- both valid owned-stop close reasons;
- four startup milestones;
- local-release-before-remote-stop ordering;
- stop idempotence, deadline, reconnect, reset, and deinit behavior;
- disclosure before microphone access;
- bounded captions and final-only accessibility announcements;
- mute and presentation behavior;
- WebView permission, navigation, retention, and cleanup boundaries;
- exact static resource packaging and production bootstrap;
- text, delegation, approval, selection, lifecycle, and character continuity;
- one complete fake-server wire path; and
- the canonical Debug, Swift, Release, Node, Character, and bundle gate.

Tests of private task-owner identities, barrier arrangement, generator output,
Xcode object IDs, fake implementation mechanics, duplicated milestone
permutations, and superseded source-text invariants are removed or
consolidated.

## Documentation

This document and `docs/live-voice-release-checklist.md` are the maintained
live-voice documentation.

The four superseded live-voice design and implementation-plan files under
`docs/superpowers/` are removed. No process-history plan remains in the final
product tree.

## Delivery Sequence

1. Accept a valid owned `transport_closed` stop settlement.
2. Introduce and test the epoch-bound remote-session handle.
3. Replace coordinator internals with the single session lifecycle.
4. Switch to direct two-resource packaging.
5. Remove superseded live-voice documentation.
6. Prune implementation-coupled tests.
7. Run the complete automated gate and record the remaining manual release
   evidence separately.

Each step is independently reviewable and leaves the complete relevant suite
green. Test pruning never precedes the behavior it protects.

## Acceptance Criteria

- Stop cannot reach the wire before its matching admitted Start.
- An owned normal Stop settles on either `requested` or `transport_closed`.
- Local microphone capture releases before remote Stop is admitted.
- The peer and WebView remain alive only until remote settlement or deadline.
- An old remote handle cannot affect a replacement connection.
- Disclosure, captions, accessibility, controls, character projection, text
  fallback, delegated work, and approvals remain unchanged.
- The app build has no Node generation phase and bundles exactly two voice
  resources.
- No third-party dependency is added.
- The canonical repository gate passes.
- Production, resource, test, and documentation footprint is materially
  smaller without relaxing a retained contract.
