# Live Voice P1 Cleanup Design

Status: approved on 2026-07-29

## Goal

Close two bounded-cleanup gaps without adding lifecycle abstractions or changing
successful live-voice behavior:

1. A suspended native WebKit microphone mutation must not retain the disposable
   `WKWebView` past the cleanup deadline.
2. A suspended app-server transport write must not bypass the request deadline
   or later create an unfenced realtime session.

## Constraints

- Preserve the exact Codex 0.145.0 V3 protocol and epoch-bound realtime handle.
- Preserve local-first voice teardown and the independent late-Stop obligation.
- Preserve request-local timeout behavior after a realtime write is admitted.
- Preserve ordinary text traffic when only an admitted realtime response times
  out.
- Add no dependency, generic timeout abstraction, queue, or teardown barrier.
- Keep the changes within the WebView operations boundary, app-server writer
  admission boundary, and their focused tests.

## WebKit Microphone Cleanup

`VoiceWebViewOperations` continues to keep only a weak reference to its
`WKWebView`. Its microphone mutation implementation uses WebKit's
completion-handler API rather than the Swift async overload. The strong local
receiver exists only while invoking WebKit synchronously; the completion
closure and suspended continuation do not capture the WebView.

Final local cleanup requests `.none` directly. The previous serial
`.muted`-then-`.none` sequence is removed because `.none` is the terminal
device-off state, and a stalled `.muted` completion currently prevents the
stronger terminal request from being issued.

The existing cleanup deadline remains authoritative. If the native completion
does not arrive, local release fails and the host unmounts and releases its
WebView. The suspended operations task may remain until WebKit completes, but
it owns no WebView, host, microphone media, or presentation state.

## App-Server Write Admission

The existing per-request deadline remains the single clock. Realtime request
timeouts continue to use request-local response behavior after transport
admission.

When that deadline fires, `CodexAppServer` determines whether the timed-out
request is still represented by the queued or in-flight writer entry:

- If the write is still pending admission, the connection epoch is uncertain.
  The server begins shutdown for that epoch. Shutdown synchronously fences the
  epoch and writer generation and captures queued and in-flight receipts. Its
  completion task fails those receipts before stopping the transport.
  `openRealtime` or `admitStop` therefore returns a bounded transport-closed
  failure.
- If the write is no longer queued or in flight, admission is proven. Only the
  response promise times out, matching the current request-local behavior.

The admission decision is conservative at the actor boundary. If bytes may
have reached the transport but admission completion has not returned to the
actor, the server shuts down the epoch. This prevents a late write completion
or response from becoming owned by a replacement connection.

No receipt is failed in isolation. A failed admission receipt is always paired
with epoch fencing and transport shutdown.

## Error and Lifecycle Behavior

- WebKit cleanup timeout continues to surface `captureDidNotRelease`.
- A stalled realtime write surfaces a transport-closed failure because its
  connection epoch is intentionally retired.
- An admitted realtime request with no response continues to surface
  `requestTimedOut` without disconnecting text traffic.
- Shutdown remains idempotent and rejects callbacks, responses, and writes from
  the retired epoch.
- Late completion of the stopped transport cannot restore realtime
  availability or satisfy an old receipt.

## Test Design

### WebKit

- Use a real `WKWebView` subclass whose microphone-state completion is held by
  an external test controller.
- Start the concrete operations call, drop the test's strong WebView reference,
  and prove the WebView deallocates while the completion remains pending.
- Resume the held completion so the test leaves no suspended continuation.
- Update the local-release contract to assert a direct `.none` request with no
  preceding `.muted`.

### App server

- Suspend the realtime Start transport send beyond the request deadline.
- Assert `openRealtime` completes with transport closure, the connection epoch
  is shut down, and the stalled receipt cannot later become admitted.
- Retain the existing test proving that a successfully admitted Start whose
  response times out remains request-local and leaves text requests usable.
- Exercise late transport completion or response delivery after fencing and
  prove it cannot revive the retired epoch.

## Acceptance Criteria

- A hung native microphone mutation cannot retain the real `WKWebView`.
- Local cleanup issues `.none` directly.
- A realtime Start or Stop write cannot remain in admission beyond the request
  deadline.
- Admission timeout always fences and shuts down the affected connection epoch.
- A late send or response cannot create an owned session on a retired epoch.
- Response timeout after proven admission remains request-local.
- Focused and canonical repository gates pass.
