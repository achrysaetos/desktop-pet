# Live Voice Simplification Design

## Objective

Reduce the live-voice feature to the smallest coherent implementation that
preserves its approved user-visible behavior, protocol compatibility, privacy
boundaries, and teardown reliability.

The cleanup must improve correctness before reducing code. It must not remove a
defense solely to achieve a line-count target, and it must not introduce a new
framework to replace an old one.

## Current Scope

Relative to `b843381`, the live-voice feature currently adds:

- 6,252 net production and resource lines;
- 13,692 test and test-support lines;
- 20,231 total added lines across 55 files;
- 224 automated feature tests.

The desired production and resource footprint is approximately 3,400–3,900
net feature lines. The desired test and test-support footprint is
approximately 7,000–8,000 lines with roughly 125–145 behavior-focused tests.
These are review targets, not quotas.

## Global Constraints

- Support only the exact stable Codex `0.145.0` V3 realtime protocol.
- Preserve ordinary text fallback whenever live voice is unavailable.
- Add no third-party media, networking, state-machine, or testing dependency.
- Keep raw audio out of Desktop Pet native state and JSONL.
- Keep SDP, captions, realtime identifiers, and voice errors out of Desktop
  Pet persistence and logging.
- Preserve the existing stock-Codex SQLite logging disclosure.
- Treat the repository, local unsigned app bundle, local user, and configured
  Codex installation as trusted for this local-build target.
- Treat exact version checks as compatibility checks, not executable
  authentication.
- Do not add partial runtime signing, digest, or plugin-directory hardening.
  A distributed build requires a separate coherent signing and trust design.
- Keep P2 cleanup out of a correctness task unless the P2 behavior blocks the
  simpler architecture.

## Required Correctness Changes

### Same-thread restart barrier

An abnormal realtime close records a bounded failure and begins teardown, but
does not settle remote ownership. A same-thread restart remains blocked until
one of these events proves the old notification stream is drained:

- a `closed(requested)` notification received after the cleanup stop was
  enqueued;
- the remote deadline, which produces a reconnect-required failure;
- an app-server connection reset;
- proof that no realtime start could have been sent.

A successful stop response does not settle remote ownership because it does
not prove that older notifications have drained.

### Ordered, backpressured event delivery

`ProcessRPCTransport` remains the single ordered event-delivery boundary.
`CodexAppServer` awaits the short application reducer directly. The
lock-backed, unbounded `OrderedEventDispatcher` is removed.

The application event callback may validate and reduce state synchronously,
then enqueue owned effects. It may not await WebKit operations or app-server
RPCs inline.

### First-use privacy disclosure

Before the first microphone request, the conversation surface presents a
versioned disclosure and requires explicit continuation. It states that:

- Desktop Pet keeps live media and captions in memory;
- stock Codex `0.145.0` may persist SDP, transcripts, and realtime/output
  payloads in its diagnostic SQLite database;
- delegated ordinary turns retain their normal persistence behavior;
- canceling the disclosure does not request microphone access.

Acceptance persists only a disclosure version identifier, not content or
session data. Changing the pinned Codex version or logging boundary changes
the disclosure identifier.

### Public WebKit API

Microphone capture cleanup uses the public macOS 12+ async
`WKWebView.setMicrophoneCaptureState(_:)` API. The deployment target is macOS
14. The dynamic selector, raw IMP lookup, and `unsafeBitCast` are removed.

## Target Architecture

```text
ProcessRPCTransport
  exact-version probe and selected launch profile
          |
CodexAppServer
  request correlation
  request-local realtime timeout policy
  minimal start/stop RPCs
  ordered writes
  awaited event publication
          |
PetSession
  selected-thread authority
  one voice-start eligibility result
  lifecycle routing
          |
LiveVoiceCoordinator
  one internal phase
  one generation
  milestone set
  remote gate
  small owned effect set
          |
VoiceWebViewHost
  dedicated nonpersistent WebView
  one-shot microphone permission
  structured JavaScript calls
  local release verification
          |
WebRTC runtime
  capture, peer connection, playback, mute, teardown
```

Each layer owns one state model. Stale-callback protection is retained only
where that layer can receive callbacks from a replaced dependency.

## Bridge and Protocol Design

`CodexAppServer` retains:

- existing request correlation;
- one connection epoch;
- FIFO ordering for outbound JSONL;
- connection-fatal timeout behavior for ordinary requests;
- request-local timeout behavior for realtime start and stop;
- a compensating stop when a realtime start may have been written;
- minimal V3 start and stop request shapes;
- output-audio notification opt-out;
- voice-local handling of malformed recognized realtime notifications.

It removes:

- `OrderedEventDispatcher`;
- production writer lifecycle observers used only by tests;
- generic writer lifecycle events and IDs;
- duplicated one-shot result types;
- connection behavior created only to support detached event delivery.

Direct transport writes may replace the current FIFO only after a focused test
proves that cancellation cannot allow a cleanup stop to overtake its start.
Otherwise, retain a small FIFO with no observer framework.

Version parsing, launch selection, and initialized-version validation remain
bounded and exact. The probe and launch use the same resolved executable URL
to prevent benign path changes between those operations.

## Coordinator Design

The public `LiveVoiceState` and presentation behavior remain unchanged. The
internal authority becomes an associated-value phase:

```swift
enum Phase {
    case unavailable(LiveVoiceUnavailableReason)
    case idle
    case starting(Session)
    case active(Session)
    case stopping(StopContext)
    case failed(VoiceFailure)
}
```

The starting session stores a `Milestones` option set for:

- start request accepted;
- validated `started` notification;
- SDP answer applied;
- peer connected.

The stop context stores one remote disposition, one retained failure, local
release completion, terminal host completion, and the minimum tasks needed to
finish teardown. Invalid combinations must not be representable through
unrelated optional properties.

One generation protects media and app-server effects. Caption and speaking
timers may also use small revision values. Generic task-owner objects,
duplicated host teardown ownership, three independent barriers, and repetitive
task-clearing helpers are removed.

The coordinator preserves:

- all four startup milestones;
- the 20-second negotiation deadline;
- the 2-second confirmed-stop deadline;
- local generation invalidation and track shutdown before remote stop;
- requested-close, deadline, and connection-reset restart rules;
- one-stop idempotence;
- bounded captions and final replacement;
- caption publication coalescing;
- assistant-speaking tail behavior;
- mute through track enablement;
- no automatic restart.

## WebKit Host Design

The host retains:

- a dedicated nonpersistent `WKWebView`;
- a live, noninteractive, accessibility-hidden media mount;
- a weak script-message handler;
- exact WebView, generation, main-frame, document, and content-world checks;
- one-shot microphone-only permission;
- camera and display denial;
- structured SDP arguments;
- bounded bridge events;
- external navigation and popup denial;
- AirPlay denial;
- late-capture track cleanup;
- stopping of local and remote tracks;
- remote video rejection;
- data-channel payload discard;
- native and JavaScript capture-release verification;
- bounded cleanup and forced host destruction after failure.

It removes or reduces:

- the raw Objective-C microphone API invocation;
- general WebView operation abstractions used only by tests;
- multiple-waiter readiness for a one-shot page;
- duplicated pending-operation state;
- an oversized bridge envelope unrelated to actual event shapes;
- exact directory inventory and symlink checks under the documented local
  trust model;
- browser delegate machinery for capabilities unreachable after exact-page
  navigation denial.

Page-side display-capture mutation is removed only after a focused WebKit test
confirms native capture-type denial for the supported deployment target.

## Resource Design

The WebRTC runtime remains dependency-free and testable. It preserves:

- audio-only `getUserMedia`;
- stale-generation track stopping;
- ICE-complete offer creation;
- answer application;
- track-level mute;
- remote audio playback;
- remote non-audio track rejection;
- `oai-events` discard without buffering;
- complete local and remote teardown.

The app bundles only resources that execute. Two packaging outcomes are
acceptable:

1. a small HTML shell loading a local script/module, after a focused WKWebView
   file-URL and CSP spike succeeds; or
2. one generated inline `voice.html`, while source modules remain outside the
   copied resource directory.

The current external ES-module approach is not assumed to work. If generated
HTML remains, generation becomes a normal deterministic input-to-output build
step with declared inputs and outputs, not an always-out-of-date source-tree
inventory check.

## Session and Presentation Design

`PetSession` owns one typed start-eligibility result covering connection,
selected thread, thread switching, input submission, and ordinary active turn.
The UI consumes that same result. The coordinator still guards its own phase
and media mount.

Task or folder selection invalidates the voice generation and begins local
release immediately. It may wait for the bounded local-release result when
needed to preserve the microphone-safety guarantee, but it does not wait for
the remote deadline. Remote cleanup drains independently, and another voice
start remains blocked until remote ownership settles.

The presentation retains:

- Start, Retry, Mute, Unmute, and End actions;
- disabled reasons;
- user and assistant captions;
- final-only accessibility announcements;
- disabled typing while voice is starting or active;
- status-menu Mute/Unmute and End while the conversation panel is collapsed;
- semantic assistant-speaking projection to the character;
- sleep, lock, disconnect, WebKit termination, selection, and quit teardown.

Projection structs, policy wrappers, and dispatch protocols that exist only to
make these small behaviors unit-testable are replaced by direct value mapping
or pure policy functions.

## Test Design

Tests assert public invariants at the lowest useful layer:

- pure reducers, codecs, policy tables, request shapes, bounds, launch
  classification, UI projection, and JavaScript runtime;
- deterministic actor/component behavior for AppServer, session ownership,
  coordinator effects, captions, accessibility, and host cleanup;
- a small number of real process and WebKit boundary smoke tests;
- five fake-server integration paths:
  - complete happy path;
  - teardown while SDP answer is pending;
  - voice-local failure with text survival;
  - remote-unknown failure followed by reconnect;
  - privacy plus delegated-turn and approval continuity.

Tests of task-owner tokens, production test observers, exact injected
JavaScript source strings, fixed Xcode object IDs, custom test-double
semantics, and duplicated milestone/outcome matrices are removed.

Polling and real-time sleeps are replaced by continuations, clocks, or explicit
effect reduction where practical. One repository command runs:

- both Node voice suites;
- the Swift suite;
- the Release build;
- Character checks.

Manual release evidence remains required for real Codex `0.145.0`, microphone
permission and denial recovery, audio routes, sleep/lock, backend failure,
Instruments leak checks, and observed SQLite logging/disclosure accuracy.

## Implementation Sequence

1. Land isolated correctness, backpressure, disclosure, and public-WebKit-API
   changes with focused regression tests.
2. Establish the canonical automated gate.
3. Simplify AppServer signaling and remove production test hooks.
4. Simplify WebKit host and resource packaging after focused spikes.
5. Replace coordinator internals with the explicit phase model.
6. Consolidate session eligibility, selection behavior, UI, status, character,
   and lifecycle plumbing.
7. Consolidate tests only after their behavioral coverage exists at the new
   boundaries.
8. Run the complete automated gate and manual release checklist.

Each numbered stage is independently reviewable and must leave the automated
suite green.

## Deferred P2 Work

The following may remain after this cleanup:

- generic canceled queued RPCs executing after cancellation;
- screen sleep continuing an explicitly started voice session;
- backend-message substring classification where no typed code exists;
- malformed current-page bridge events being ignored instead of failing the
  host;
- bounded stderr potentially containing backend-provided text;
- distribution signing, Hardened Runtime, sandboxing, notarization, and Codex
  authenticity policy;
- upstream `call_id_not_found`, physical route behavior, and Codex SQLite
  retention behavior.

Deferred items must not be made worse, hidden, or represented as solved.

## Acceptance Criteria

- The abnormal-close stale-notification regression is fixed.
- Event delivery is ordered and backpressured without an unbounded app queue.
- First capture requires versioned logging-disclosure acceptance.
- No raw IMP or `unsafeBitCast` is used for WebKit microphone state.
- All approved controls, captions, accessibility, status, character, text,
  delegation, and approval behavior remains.
- All required startup and teardown invariants remain covered.
- The feature adds no dependency.
- The complete automated gate passes.
- The production/resource implementation is materially smaller, with a target
  of 3,400–3,900 net feature lines.
- The test suite is behavior-focused and materially smaller, with a target of
  7,000–8,000 feature test/support lines.
