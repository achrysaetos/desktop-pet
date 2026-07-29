# Live Voice Architecture

Status: approved for consolidation on 2026-07-28

## Goal

Provide live voice for the selected Codex thread through the Codex 0.145.0
V3 realtime protocol while keeping the implementation small, auditable, and
safe around microphone ownership and remote-session teardown.

The consolidation fixes release-blocking lifecycle and memory risks, then
removes optional v1 machinery that does not serve Start, Mute, End, remote
audio, accessibility, privacy, or deterministic teardown. Distribution
signing and broader product-policy changes remain deferred.

## Considered approaches

### 1. Patch the existing coordinator

Add another ordering flag, another startup timer, and a queue limit to the
current implementation.

This is the smallest immediate diff, but it preserves the same task-owner and
barrier structure that caused the ordering and watchdog gaps. It is rejected
because each fix increases the future audit surface.

### 2. Consolidate lifecycle ownership and reduce the v1 surface

Keep the proven protocol and WebKit boundaries, but represent one call as one
session-owned lifecycle. Give remote signaling an explicit ordered admission
contract, apply one absolute startup deadline, and deliver mapped events with
direct backpressure. Retain only the user-visible behavior needed for a reliable voice
call.

This is the selected approach. It fixes the release blockers at the boundaries
where they originate and permits mechanical deletion of overlapping state,
captions, transcript-derived speaking animation, duplicate retry policy, and
generated-resource machinery.

### 3. Rewrite as a bare voice prototype

Replace the implementation wholesale with only a happy-path WebRTC call.

This would minimize line count but discard the lifecycle, accessibility, and
privacy behavior already proven necessary. It is rejected.

## Architecture

The selected thread and existing `CodexAppServer` remain authoritative.
Starting voice creates one session context that owns:

- its generation and thread identifier;
- the disposable media WebView host;
- the single structured startup/lifecycle task;
- whether the matching remote start was admitted;
- the retained terminal failure and reconnect requirement; and
- one idempotent teardown task.

The data flow remains:

1. The conversation requests Start for the selected thread.
2. The media host obtains microphone permission and creates a WebRTC offer.
3. The app-server admits and writes `thread/realtime/start`.
4. The coordinator validates the started notification and answer SDP.
5. The media host applies the answer and plays the remote audio track.
6. End first destroys local capture, then orders the matching remote stop
   after start admission.

No second app-server, thread model, transcript store, or native WebRTC
dependency is introduced.

The retained UI surface is explicit Start, Mute or Unmute, End, a concise
state/failure label, and native fallback access to End. Captions and
transcript-derived character speaking state are omitted from v1 because they
are not required for the call and do not measure actual audio playback.

## Required invariants

### Remote ordering

Every start attempt has an identity. A stop for that attempt cannot reach the
wire before its start has either been admitted or proved unsent. Cancellation
does not remove a write that has already been admitted.

The app-server boundary exposes start admission separately from remote request
completion, or equivalently buffers an early stop by attempt identity. The
coordinator does not infer wire ordering from Swift task scheduling.

### Startup deadline

One absolute deadline begins when Start is accepted. It covers page readiness,
JavaScript bootstrap, microphone acquisition, offer creation, remote start,
answer application, and peer connection.

Expiry always initiates authoritative local teardown. A later negotiation
milestone may improve the displayed diagnostic but does not replace the
absolute deadline.

### Event delivery

The app-server reader awaits each mapped-event handler before reading the next
event, so there is no application-level event queue. The bounded operating-system
pipe and capped JSON framing provide producer backpressure; transcript
notifications are ignored.

### Teardown

Teardown is idempotent and local-first:

1. Stop tracks and destroy or release the media WebView.
2. If remote start was admitted, enqueue the matching stop after it.
3. Await the requested-close notification within a bounded interval.
4. Require app-server reconnect if the close identity is ambiguous or teardown
   cannot be proven.

Codex 0.145.0's close notification has no per-session identifier, so the
requested-close/reconnect fence remains necessary.

## Media boundary

The dedicated WebView remains nonpersistent and local-file-only. It retains:

- a one-shot, main-frame, microphone-only permission gate;
- CSP and navigation confinement;
- exact frame, content-world, origin, and generation checks;
- bounded SDP and control messages;
- argument-bound SDP rather than JavaScript interpolation; and
- a bounded forced-disposal fallback.

The host uses typed public WebKit async APIs. Bridge messages use a small fixed
schema with a control-message-sized bound. Cleanup is exposed as one
idempotent stop-and-dispose operation rather than several public proof paths.

The runtime is shipped in one canonical source form without a committed
generated copy or a mandatory Node build phase.

## App-server boundary

Voice adds only:

- experimental initialization capability fields;
- exact audited Codex 0.145.0 gating;
- realtime start and stop operations with ordered admission;
- typed realtime event mapping and bounded payloads; and
- direct awaited mapped-event delivery.

Generic reconnect, writer-generation, and shutdown behavior that is not needed
for these contracts should return to the simpler pre-feature implementation
or be isolated as a separate concern.

## Testing

Tests are behavior-first and deterministic:

- A deliberately adversarial remote double holds start admission, accepts End,
  then releases start; observed wire order must remain start then stop.
- A controllable clock covers never-ready, never-bootstrapped, and
  microphone-acquired-but-no-event startup hangs.
- A blocked mapped-event handler proves the reader applies direct producer
  backpressure without an application queue.
- Existing protocol-shape, permission, local-first teardown, reconnect fence,
  and one end-to-end signaling suite remain.

Scheduler repetition, `Task.yield()` loops, source-text parsers, and tests of
test fakes are not substitutes for these behavioral contracts.

Implementation plans and superseded design process documents are not shipped
as product artifacts. This architecture record and the release checklist are
the maintained documentation.

## Privacy and release scope

The app does not add its own voice logging or persistence. Stock Codex may
retain realtime diagnostics in its own storage, so the UI and documentation
must not promise ephemeral local data.

This pass remains scoped to the local-development distribution described by
the README. Developer ID signing, Hardened Runtime, first-use retention
acknowledgement, display-sleep policy, stderr redaction, and executable
identity pinning are tracked as later release work.

## Acceptance criteria

- Stop can never be written before the matching admitted start.
- Every accepted Start reaches connected, a terminal error, or bounded
  teardown without relying on a browser bridge milestone to arm its deadline.
- Mapped-event delivery has no application queue and applies producer
  backpressure directly.
- Local microphone capture is released before remote teardown is awaited.
- Text-mode behavior and fallback remain unchanged.
- Start, Mute or Unmute, End, remote audio, accessibility, failure state, and
  native fallback End remain functional without captions or speaking
  inference.
- Production and test code are materially smaller or simpler after the
  consolidation; no new parallel lifecycle mechanism is added.
