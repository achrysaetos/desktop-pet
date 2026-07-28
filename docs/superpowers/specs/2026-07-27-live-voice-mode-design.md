# Live Voice Mode Design

**Status:** Approved design
**Date:** 2026-07-27
**Protocol target:** Codex `0.145.0`, realtime conversation V3
**Release caveat:** Stock `0.145.0` persists trace-level realtime payloads in
its own SQLite log database; Desktop Pet cannot disable that sink.

## Summary

Add opt-in, full-duplex live voice to Desktop Pet by combining the existing
Codex app-server connection with a dedicated, short-lived WebRTC media host.
The app-server remains the sole owner of Codex threads, turns, tools, and
approvals. A new nonpersistent `WKWebView` owns only microphone capture,
`RTCPeerConnection`, and remote audio playback. SDP signaling crosses the
existing JSONL connection; raw audio travels directly over WebRTC.

This preserves the project's defining constraint: Desktop Pet stays a thin
client over one long-lived Codex process, with no second task or transcript
database. The implementation adds two focused units:

- `LiveVoiceCoordinator`, which owns the logical voice-session state machine;
- `VoiceWebViewHost`, which owns the browser media lifecycle.

The existing character web view remains capture-free and receives only a
semantic speaking signal. Voice is experimental and gated to the exact audited
Codex version because the realtime API is experimental and does not expose
capability negotiation.

## Goals

- Start a live, full-duplex voice session from one explicit native user action.
- Work with the user's normal Codex/ChatGPT login through V3 WebRTC.
- Preserve V3's delegated Codex workflow, including ordinary thread, turn,
  item, tool, and approval events.
- Keep the current single app-server and selected thread as the source of truth.
- Keep media, SDP, and ephemeral captions out of Desktop Pet-owned persistence
  and logs, and disclose the stock Codex logging boundary.
- Contain microphone permission and playback privileges to a dedicated,
  disposable media host.
- Make start, mute, end, interruption, failure, sleep, and teardown behavior
  deterministic and testable.
- Keep text mode fully usable when voice is unavailable or a voice session
  fails.
- Add only the protocol fields and UI controls required for the first useful
  release.

## Non-goals

- A native `AVAudioEngine` or AVFoundation media transport.
- App-server websocket audio chunks or direct provider API-key handling.
- A second app-server, thread, turn model, transcript store, or message history.
- Desktop Pet persisting audio, SDP, realtime transcripts, or voice-session
  identifiers.
- Reusing or weakening the security policy of the character web view.
- A voice picker, model picker, custom realtime prompt, or handoff policy UI.
- `thread/realtime/appendText`, `appendAudio`, or `appendSpeech` support.
- Letting voice answer approval requests or alter the configured reviewer.
- Automatic restart after network loss, process restart, wake, or backend error.
- Background microphone capture before an explicit Start Voice action.
- Generalizing the internal character protocol merely because both protocols
  happen to use the label "version 3."

## Audited protocol authority

The contract in this design is pinned to the official `openai/codex` tag
`rust-v0.145.0`, commit `25af12f7e61572b0bc18ddb1008be543b91519b0`.
The relevant sources are:

- [App-server realtime API overview](https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/app-server/README.md#L898-L970)
- [Realtime request and notification types](https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/app-server-protocol/src/protocol/v2/realtime.rs#L14-L303)
- [Realtime session and WebRTC behavior](https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/core/src/realtime_conversation.rs#L1119-L1375)
- [Realtime authentication paths](https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/core/src/realtime_conversation.rs#L1559-L1583)
- [Realtime sideband payload logging](https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/codex-api/src/endpoint/realtime_websocket/methods.rs#L476-L525)
- [Realtime offer logging](https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/codex-api/src/endpoint/realtime_call.rs#L129-L136)
- [App-server SQLite log attachment](https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/app-server/src/lib.rs#L564-L643)
- [SQLite log filter](https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/state/src/log_db.rs#L53-L62)
- [SQLite event persistence](https://github.com/openai/codex/blob/rust-v0.145.0/codex-rs/state/src/log_db.rs#L203-L248)

Codex app-server uses JSON-RPC-shaped messages without the
`"jsonrpc": "2.0"` member. The current stdio transport remains newline-delimited
JSON. No transport rewrite is needed.

The app-server's `realtime_conversation` feature is marked under development
and defaults to disabled. A voice-capable `0.145.0` process must therefore be
launched as:

```text
codex --enable realtime_conversation app-server --stdio
```

The feature flag is global and must precede the `app-server` subcommand. It
must also be selected before the initialize response reveals the running
version. To preserve text mode on older or unknown Codex binaries, launch
configuration performs one bounded, read-only `codex --version` preflight:

1. An exact `0.145.0` result selects the flagged command above.
2. A mismatch, unparsable result, or preflight failure selects the existing
   unflagged `codex app-server --stdio` command and marks voice unavailable.
3. The initialize response remains authoritative after connection. Voice is
   enabled only when both the preflight and initialized versions are exact
   `0.145.0`; disagreement is a text-compatible warning.

This one extra subprocess is preferable to unconditionally passing a feature
name that an older binary may reject before text mode can initialize. The
preflight reuses the resolved login-shell environment, has a five-second
deadline, and never becomes a reason to withhold the unflagged text launch.

Realtime methods are also experimental at the app-server boundary. A process
launched in exact-version voice mode must initialize with
`experimentalApi: true` and opt out of
`thread/realtime/outputAudio/delta`, because WebRTC owns output media and
forwarding high-rate base64 audio through the ordered JSONL event path would
waste memory, CPU, and main-actor time:

```json
{
  "clientInfo": {
    "name": "macos_pet",
    "title": "macOS Pet",
    "version": "0.1.0"
  },
  "capabilities": {
    "experimentalApi": true,
    "mcpServerOpenaiFormElicitation": true,
    "optOutNotificationMethods": [
      "thread/realtime/outputAudio/delta"
    ]
  }
}
```

Opt-out matching is exact. The implementation must not use a prefix or assume
unknown notification filtering. Text-only fallback launch uses the existing
initialize capabilities without experimental voice fields, avoiding another
compatibility dependency on the mismatched binary.

## V3 contract

### Start request

The minimal request is:

```json
{
  "id": "<request id>",
  "method": "thread/realtime/start",
  "params": {
    "threadId": "<selected thread id>",
    "version": "v3",
    "outputModality": "audio",
    "transport": {
      "type": "webrtc",
      "sdp": "<browser offer SDP>"
    }
  }
}
```

All four fields are intentional:

- `threadId` binds voice to Desktop Pet's selected Codex thread.
- `version: "v3"` is mandatory in the client. Omitting the version on the
  WebRTC path defaults to V1, not V3.
- `outputModality: "audio"` is required for spoken output.
- `transport.type: "webrtc"` selects the ordinary-login-compatible media path,
  and `sdp` carries the browser-generated offer.

The first release omits every optional policy field:

- `model`
- `prompt`
- `realtimeSessionId`
- `voice`
- `includeStartupContext`
- `initialItems`
- `clientManagedHandoffs`
- `flushTranscriptTailOnSessionEnd`
- `codexResponsesAsItems`
- `codexResponseItemPrefix`
- `codexResponseHandoffMode`

Omission deliberately selects these `0.145.0` behaviors:

| Omitted field | Audited behavior |
|---|---|
| `model` | Configured V3 model, otherwise the tag's internal Frameless Bidi default |
| `prompt` | Configured/default backend prompt |
| `realtimeSessionId` | Selected thread ID |
| `voice` | Configured V1/V3 voice, otherwise the V1 bucket default (`Cove` in this tag) |
| `includeStartupContext` | `true` |
| `initialItems` | Empty |
| `clientManagedHandoffs` | `false`; app-server forwards handoffs |
| `flushTranscriptTailOnSessionEnd` | `false` |
| `codexResponsesAsItems` | `false` |
| `codexResponseItemPrefix` | None |
| `codexResponseHandoffMode` | `thinking` |

Desktop Pet must not hardcode the tag's internal model name or current default
voice into its request. Those names are implementation observations, while
omission preserves server configuration and policy.

Because the request explicitly sets V3, an omitted voice first uses the user's
configured `realtime.voice`; an incompatible V2-only configured voice fails
startup asynchronously. WebRTC also requires the effective Codex
`realtime.type` to be `conversational`. There is no request-level override, so
a user-configured transcription mode likewise becomes a bounded voice-local
startup error.

Leaving `flushTranscriptTailOnSessionEnd` at `false` means an unfinished
utterance that has not produced a handoff may be discarded when the user ends
voice. The MVP accepts that predictable behavior rather than routing ambiguous
partial speech into Codex after End.

The start response is an empty object. It means that the request was accepted;
it does not mean the realtime backend is connected or media is live. Startup
can still fail asynchronously.

### Browser offer

Before `createOffer`, the browser host must:

1. obtain a microphone stream from `getUserMedia({ audio: true })`;
2. add its audio track to the `RTCPeerConnection`;
3. create the required `RTCDataChannel` named `oai-events`;
4. create and install the local offer;
5. wait for ICE gathering to reach its usable completed state before returning
   the SDP to native code.

The data channel is part of the upstream WebRTC contract. It is not a second
native protocol surface. Its raw realtime events remain inside the media host
and are not forwarded into application state.

### Media-connected startup

The app-server emits:

1. `thread/realtime/started`
2. `thread/realtime/sdp`

The remote SDP is installed as the peer connection's answer. The coordinator
does not declare the media plane active until all of these independent facts
are true:

- the start request returned successfully;
- `started.threadId` matches the selected thread;
- `started.version` is exactly `v3`;
- bounded `started.realtimeSessionId`, when non-null, matches the selected
  thread ID because the request deliberately omitted an override;
- the bounded remote SDP was applied successfully;
- the peer connection reached its connected state.

The request response and notifications are asynchronous and may reach different
actors in a different callback order. The connecting state records milestones
instead of treating any one callback as success.

This milestone does not prove that Codex's delegation sideband is ready. In
`0.145.0`, call creation returns and the sideband-connect task is spawned
without being awaited before started/SDP are emitted. A session can therefore
be media-connected and still fail asynchronously with the documented
`call_id_not_found` error. UI may show Listening once media connects, but it
must continue treating realtime errors as authoritative.

### Notifications

The first release maps this exact subset:

| Method | Required fields | Use |
|---|---|---|
| `thread/realtime/started` | `threadId`, `realtimeSessionId: string|null`, `version` | Validate accepted V3 session |
| `thread/realtime/transcript/delta` | `threadId`, `role`, `delta` | Bounded live caption and speaking state |
| `thread/realtime/transcript/done` | `threadId`, `role`, `text` | Replace with bounded final caption |
| `thread/realtime/sdp` | `threadId`, `sdp` | Apply the WebRTC answer |
| `thread/realtime/error` | `threadId`, `message` | Fail the voice session locally |
| `thread/realtime/closed` | `threadId`, `reason: string|null` | Confirm remote closure |

`thread/realtime/itemAdded` carries an intentionally raw, unstable JSON item.
Desktop Pet does not use it to build another conversation model. Unknown
realtime items and roles are ignored safely and observably rather than treated
as fatal app-server corruption. Existing regular turn and item notifications
remain the authoritative view of delegated Codex work.

`thread/realtime/outputAudio/delta` is opted out during initialization and is
not decoded.

The app-server's realtime notifications are ephemeral protocol events. They are
not replayed or restored as conversation state on resume, which is another
reason not to make them the source of truth for tasks. This does not mean their
payloads avoid Codex's diagnostic SQLite logs; that separate boundary is
documented below.

### Stop request

Voice ends with:

```json
{
  "id": "<request id>",
  "method": "thread/realtime/stop",
  "params": {
    "threadId": "<selected thread id>"
  }
}
```

`thread/realtime/stop` ends the realtime frontend and transport.
`turn/interrupt` is a separate operation for an ordinary Codex turn and must not
be used as a substitute. If voice delegated work before it ended, that normal
turn continues through the existing external/non-pet-owned `PetSession`
lifecycle. The MVP does not invent ownership or expose a new interrupt action
for it.

The known close reasons are `requested`, `transport_closed`, and `error`.
`requested` is the expected explicit-stop barrier. `transport_closed` can be a
normal consequence of local peer teardown, but by itself it does not release a
same-thread restart because a later duplicate `requested` close may still
arrive.

### V3 delegation behavior

V3 uses Frameless Bidi `delegation.*` events while preserving the Codex Voice
behavior previously associated with V1:

```text
user speech
    |
    v
realtime frontend
    |
    +-- natural spoken response
    |
    +-- delegation.created
            |
            v
      existing Codex thread and turn
            |
            +-- ordinary items, tools, and approvals
            |
            v
      Codex result handed back to realtime frontend
            |
            v
      spoken result
```

The app-server performs the handoff. Desktop Pet should not parse speech into
`turn/start`, duplicate delegated messages, or maintain a parallel transcript.
Delegated work follows the current external/non-pet-owned turn policy: thread
activity and actionable health remain visible, and approvals continue through
the native approval path, but Desktop Pet does not claim ownership of the
turn's transcript or detailed tool history.

WebRTC supports V1 and V3 in `0.145.0`; it rejects V2. This design always
requests V3 explicitly.

## Authentication and transport decision

### Chosen: app-server signaling plus WebRTC media

The WebRTC call-creation path uses Codex's model client and existing
authenticated login. It is the only audited `0.145.0` path that fits the
product requirement of normal Codex/ChatGPT login without asking Desktop Pet to
handle a provider API key.

It also keeps raw audio away from the JSONL bridge:

```text
                    one Codex app-server
                   /                    \
      JSONL control and events          authenticated call creation
                 |                                |
                 v                                v
          LiveVoiceCoordinator <--- SDP ---> VoiceWebViewHost
                                                    |
                                                    v
                                             WebRTC media
```

### Rejected: app-server websocket audio

The websocket/audio-chunk path requires provider API-key auth, an experimental
bearer token, Codex API-key auth, or `OPENAI_API_KEY`. With ordinary
ChatGPT/SIWC auth, the audited code reports that realtime conversation requires
API-key authentication. Supporting it would add credential handling, audio
encoding, buffering, backpressure, and a second media implementation without
improving the approved normal-login experience.

### Rejected: native WebRTC or native audio engine

A native stack could remove WebKit, but it would require a new media dependency
or substantially more audio-session, codec, device-route, echo-cancellation,
and packet-lifecycle code. WebKit already provides the browser WebRTC contract
expected by Codex. Isolating it behind a narrow host preserves native ownership
of product state without importing a large media subsystem.

### Known upstream availability risk

[Open upstream issue #35094](https://github.com/openai/codex/issues/35094)
reports that, on `0.145.0` with ChatGPT authentication, WebRTC call creation can
succeed while the sideband connection fails with `404 call_id_not_found`. The
report also reproduced against a `0.146.0` alpha. This is an upstream
backend/auth integration failure, not something Desktop Pet can repair by
retrying or changing SDP.

The product response is:

- label live voice experimental;
- surface the backend message as a voice-local failure;
- tear down capture and playback immediately;
- keep the app-server and text workflow usable;
- do not have Desktop Pet start another session automatically;
- include this path in release validation.

Successful `thread/realtime/start` acceptance must never hide a later
`thread/realtime/error`.

## Current-system fit

The repository already has the right high-level seams:

- `ProcessRPCTransport` owns one Codex subprocess and framed JSONL I/O.
- `CodexAppServer` owns request correlation, the initialize handshake, typed
  protocol parsing, request timeouts, and ordered event publication.
- `PetSession` is the main-actor authority for connection, selected folder,
  selected thread, active turns, tools, approvals, and presentation state.
- `ConversationSurfaceModel` and `ConversationSurfaceView` present the selected
  thread without owning transport.
- `CharacterStateAdapter` reduces application facts into a privacy-safe
  `CharacterSnapshot`.
- `CharacterWebViewHost` already uses a nonpersistent data store, local resource
  policy, CSP, and an unconditional media-capture denial.

Voice should extend those seams instead of bypassing them. In particular:

- realtime requests belong beside existing app-server requests;
- realtime lifecycle notifications belong in the existing event mapper;
- selected-thread routing belongs in `PetSession`;
- media mechanics do not belong in `PetSession`;
- microphone permission does not belong in `CharacterWebViewHost`;
- ephemeral captions do not belong in preferences or thread history.

The existing transport delivers events serially and awaits the application
handler. Opting out of output-audio deltas is therefore a correctness and
responsiveness requirement, not merely an optimization.

The audited Codex realtime core logs non-audio realtime events at `info` and
delegated text at `debug`. The voice-capable child process must override the
inherited `RUST_LOG` with `warn`, rather than allowing a login-shell debug
setting to copy transcript fragments into captured stderr. Warning/error output
remains available for process diagnosis. Desktop Pet still sanitizes displayed
errors and never attaches SDP or caption buffers. This controls stderr only; it
does not control the upstream SQLite log layer described under Security and
privacy.

## Architecture

```text
ProcessRPCTransport
  exact-version preflight
  codex [--enable realtime_conversation] app-server --stdio
            |
            v
CodexAppServer
  initialize capability
  start/stop requests
  typed realtime notifications
            |
            v
PetSession --------------------------------------+
  selected thread, normal turns, tools,          |
  approvals, connection and selection lifecycle |
            |                                    |
            v                                    |
LiveVoiceCoordinator                             |
  one state machine, generation, bounded         |
  captions, timeouts, teardown                   |
            |                                    |
            v                                    |
VoiceWebViewHost                                 |
  mic, peer connection, data channel,            |
  remote audio, mute, media cleanup              |
            |                                    |
            +---------- semantic state ----------+
                                                   \
                                                    v
                                           presentation/character
                                           speaking fact only
```

### `CodexRealtimeModels`

Add focused protocol types rather than expanding unrelated models with loosely
typed dictionaries:

- `RealtimeConversationVersion`, accepting `v3` and preserving an unknown case
  for diagnostics;
- `RealtimeTranscriptRole`, recognizing `user` and `assistant` and safely
  ignoring unknown roles;
- typed started, transcript delta/done, SDP, error, and closed payloads;
- a small `CodexEvent` realtime subset that carries only validated fields.

One `RealtimeLimits` policy applies byte limits at the trust boundary:

| Value | Maximum |
|---|---:|
| Local or remote SDP | 256 KiB |
| Current caption per recognized role | 32 KiB |
| Backend error shown to the user | 8 KiB |
| Close reason or realtime session ID | 1 KiB |
| Role value | 64 bytes |
| Complete native/JavaScript bridge message | 272 KiB |

Normal SDP is far smaller than 256 KiB; the limit is deliberately generous
while preventing a malformed or hostile peer response from becoming unbounded
memory and JavaScript input. Captions retain only the most recent utterance for
each recognized role. Truncation occurs at a UTF-8 boundary and is represented
in UI, not silently treated as a complete transcript. User-visible strings
strip nonprinting control characters other than intentional whitespace.

An invalid required field in a recognized notification is a voice-session
error. It must not shut down the entire app-server. This differs from malformed
wire JSON, which remains a transport-level failure. The event mapper therefore
needs a nonthrowing realtime-invalid outcome that publishes a bounded
voice-protocol error; existing ordinary-notification mapping retains its
current fatal validation behavior.

### `CodexServing` and `CodexAppServer`

The MVP adds only:

```swift
func startRealtime(threadID: String, offerSDP: String) async throws
func stopRealtime(threadID: String) async throws
```

The request factory owns the exact V3 JSON. It validates the local offer size
before encoding. `CodexAppServer` continues to own request IDs, but request
timeouts gain one narrow policy distinction:

- ordinary protocol requests retain the current connection-fatal timeout;
- realtime start and stop time out or cancel their own pending request without
  shutting down an otherwise healthy app-server.

A late response to a removed realtime request ID is ignored through the
existing unknown-pending-response behavior. Realtime startup is still resolved
by its lifecycle notifications and peer state, never by a late `{}` alone.

No append or list-voices methods are added speculatively.

`CodexAppServer.verifiedVersion` and the README move to `0.145.0`. Voice support
is true only when both launch preflight and the version parsed from the
initialize response are exactly `0.145.0`. A mismatch remains a nonfatal
connection warning for the text client, but `LiveVoiceCoordinator` receives an
unavailable reason and cannot start. There is no inferred support from a newer
version because experimental API compatibility is not promised.

`ConnectionInfo` exposes this as typed voice availability rather than requiring
UI code to parse a warning string. The value incorporates launch mode and
initialized version, so a `0.145.0` server launched text-only after a failed
preflight still reports voice unavailable until the next explicit reconnect.

"Exact" means a stable release token, not merely the first numeric substring.
Both parsers preserve and reject prerelease/build suffixes such as
`0.145.0-alpha`, `0.145.0-dev`, and `0.145.0+local`. The raw version remains
available for the warning. This closes the current parser's false-positive
case without introducing general semantic-version compatibility inference.

### `LiveVoiceCoordinator`

`LiveVoiceCoordinator` is a main-actor-owned object with a single externally
observable state:

```swift
enum LiveVoiceState: Equatable {
    case unavailable(VoiceUnavailableReason)
    case idle
    case requestingPermission
    case connecting
    case listening(muted: Bool)
    case speaking(muted: Bool)
    case stopping
    case failed(VoiceFailure)
}
```

Session context stores the selected `threadID`, a monotonically increasing
local generation, startup milestones, and teardown status. Those details are
not exposed as independent booleans to the UI.

Local media generation and remote teardown context have different lifetimes.
End invalidates the media generation immediately, while a small
thread-bound teardown record survives until app-server closure is confirmed or
its deadline expires. This record contains no SDP, transcript, or media object;
it exists solely to handle a late result from a start request already sent.

The coordinator owns:

- the one active `VoiceWebViewHost`;
- start eligibility;
- asynchronous startup milestones;
- thread and generation filtering;
- mute and unmute;
- bounded user and assistant captions;
- speaking/listening derivation;
- negotiation and stop deadlines;
- idempotent teardown.

It does not own:

- the Codex process or selected thread;
- regular turn state;
- tools or approvals;
- persisted preferences;
- character motion selection.

Start is eligible only when:

- app-server is connected;
- detected Codex version is exactly `0.145.0`;
- a selected thread exists;
- no folder/thread switch or input submission is in progress;
- no ordinary local or external turn is active at the instant voice starts;
- no other voice session is starting, active, stopping, or remotely unresolved.

Once voice is active, a V3 delegation may naturally create an ordinary turn.
That turn remains owned by `PetSession` and does not end the voice session.

The coordinator never overlaps realtime starts. Most realtime notifications
carry a thread ID but no voice-session ID, so a local generation can reject
stale WebKit callbacks but cannot distinguish two concurrent app-server
sessions on the same thread. If remote close is not confirmed before the stop
deadline, voice enters a `remoteStateUnknown` failure and cannot restart until
the app-server connection is reset. Text remains available. This is safer than
guessing that a late same-thread notification belongs to a new session.

### `VoiceWebViewHost`

This is a dedicated, nonpersistent media component created only for an active
or starting voice generation. It is not a general browser.

It owns:

- a `WKWebViewConfiguration` used nowhere else;
- a minimal bundled `voice.html` and `voice.js`;
- `getUserMedia`;
- the local microphone track;
- one `RTCPeerConnection`;
- the required `oai-events` data channel;
- a remote `<audio>` element;
- offer generation and answer application;
- actual track-level mute;
- peer state callbacks;
- idempotent local teardown and native capture-state verification.

The host is a small transparent, noninteractive view retained in a live window
hierarchy only while voice is starting or active. WebKit media behavior can
depend on a live view and page lifecycle; an off-tree hidden utility object is
not a reliable media owner. The host is non-hit-testable and excluded from the
accessibility hierarchy so it cannot intercept native conversation controls.

Its configuration:

- uses `WKWebsiteDataStore.nonPersistent()`;
- permits audio autoplay only in this dedicated configuration;
- disables AirPlay routing from the web view;
- loads exactly the bundled voice document with the narrowest resource-read
  scope;
- denies external and user-initiated navigation;
- denies new windows, downloads, dialogs, authentication challenges, and file
  selection;
- contains no credential, cookie, thread transcript, or app-server object;
- uses a strict CSP with no remote scripts, images, frames, or `fetch`;
- exposes only a generation-bound native message interface.

The script-message bridge uses a weak proxy and removes every handler before
destroying the web view. JavaScript callbacks carry the generation explicitly;
neither `WKUserContentController` nor an outstanding JavaScript promise may
retain the coordinator or revive a disposed host. If a stale `getUserMedia`
promise resolves after cancellation, JavaScript immediately stops every track
instead of publishing the stream.

Native-to-JavaScript SDP transfer uses structured arguments, such as
`callAsyncJavaScript`, rather than interpolating SDP into source code. Messages
from JavaScript are schema-checked and size-bounded before use.

The peer accepts audio only. Any remote video track is stopped and ignored.
The `oai-events` channel exists for protocol compatibility, but its messages
are neither forwarded, parsed into app state, nor logged. Its handler discards
input without buffering.

The existing character host's blanket capture denial remains unchanged. The
new host's media delegate grants only microphone capture when all conditions
hold:

- the user just invoked native Start Voice;
- the one-shot permission arm has not been consumed;
- the callback belongs to the current host and generation;
- the request came from the current main frame and exact bundled document;
- the requested capture type is microphone only.

Camera, screen/display, combined capture, subframe, stale-generation, foreign
origin/document, and unarmed requests are denied. The permission arm is
consumed whether the request is granted or rejected, preventing a page from
reusing one click for later capture.

The relevant WebKit APIs are documented in Apple's
[media-capture permission delegate](https://developer.apple.com/documentation/webkit/wkuidelegate/webview%28_%3Arequestmediacapturepermissionfor%3Ainitiatedbyframe%3Atype%3Adecisionhandler%3A%29)
and
[media playback policy](https://developer.apple.com/documentation/webkit/wkwebviewconfiguration/mediatypesrequiringuseractionforplayback).

### `PetSession`

`PetSession` remains the application authority. It:

- owns or receives the coordinator through a narrow dependency;
- forwards matching realtime lifecycle events in the existing ordered handler;
- supplies connection info, selected thread, and ordinary-turn eligibility;
- stops voice before changing folder or selected thread;
- stops voice on disconnect, reconnect, sleep/lock, and app termination;
- keeps delegated thread activity and approvals on their current external-turn
  path without exposing pet-owned transcript/tool detail;
- publishes a semantic voice speaking/listening state for presentation.

Realtime transcripts never update `responseText`, `composerText`, recent
threads, preferences, or task history.

The session must invalidate the voice generation before awaiting any remote
operation during thread replacement or shutdown. That prevents a late WebKit or
app-server callback from reviving obsolete UI.

The app-server transport waits for each application event handler before it can
deliver the next JSONL message. Realtime event handling must therefore be a
synchronous state reduction: validate, update coordinator state, and enqueue
effects. It must never await WebKit, `startRealtime`, or `stopRealtime` inline.
In particular, an error/closed handler cannot wait for a stop response that is
queued behind that same handler. Media and RPC effects run in owned,
generation-bound tasks after event delivery returns.

### Conversation UI

The conversation surface adds one microphone control next to the composer.
Its label and action derive from `LiveVoiceState`:

- unavailable: disabled with the exact reason in help/status UI;
- idle: Start Voice;
- requesting permission or connecting: Cancel/End;
- listening: Mute and End;
- speaking: Mute and End;
- muted: Unmute and End;
- stopping: disabled progress;
- failed: error plus a safe retry only when remote state is known closed.

Typing is disabled while a voice session is starting or active. The MVP does
not translate typed input into `thread/realtime/appendText`.

Collapsing the conversation bubble does not stop voice. While voice is starting
or active, the status menu exposes Mute/Unmute and End Voice so the user never
loses control of capture. Explicit End, thread/folder replacement, disconnect,
reconnect, sleep/lock, media-process termination, and quit do stop it.

Only the latest bounded user and assistant captions are displayed. Deltas are
coalesced to at most one UI publication per 100 ms. A `done` event replaces its
role's accumulated delta text. Captions clear on end, task change, or failure.
They are memory-only and are not a substitute for Codex's persisted thread.

VoiceOver receives meaningful control/state labels and final captions, not
every transcript delta. Keyboard focus and activation work without a pointer.
Reduced Motion suppresses new voice-specific visual motion, not audio or
capture.

### Character integration

Desktop Pet's internal character message protocol is already version 3. It is
unrelated to Codex realtime V3 and is not bumped merely to add voice.

The character receives only semantic presentation state:

- assistant speech contributes to the existing streaming/speaking visual fact;
- listening may select a quiet focused pose without increasing render
  frequency;
- mute and failure return to the state implied by ordinary session activity.

`CharacterSnapshot.isStreaming` should be derived from ordinary assistant
streaming OR live assistant speech. This reuses the renderer's existing mouth
and speaking behavior. Audio samples, SDP, transcript text, WebRTC state,
thread IDs, and realtime session IDs never cross the character bridge.

## Lifecycle

### Start

```text
native Start Voice
        |
        v
increment generation and arm one microphone grant
        |
        v
create and mount VoiceWebViewHost
        |
        v
getUserMedia -> track + oai-events channel -> local SDP offer
        |
        v
thread/realtime/start (V3, audio, WebRTC offer)
        |
        +---- empty response: mark request accepted, keep connecting
        |
        +---- started: validate thread and V3
        |
        +---- sdp: apply bounded remote answer
        |
        v
peer connected
        |
        v
listening
```

The microphone permission wait itself is user-controlled and has no artificial
deadline because capture has not started. As soon as `getUserMedia` resolves
with a live track, the host reports `captureStarted` and the coordinator starts
one injected 20-second deadline covering offer creation, ICE gathering, start
RPC acceptance, started/SDP notifications, answer application, and peer
connection. This prevents a live microphone from remaining open indefinitely
while offer or signaling work stalls. Timeout cancels any outstanding start
task and triggers local teardown plus best-effort remote stop.

### Listening and speaking

- A user transcript delta updates the bounded user caption.
- A user transcript done event replaces it with the bounded final text.
- An assistant transcript delta changes active state to speaking and updates
  the assistant caption.
- An assistant done event replaces the caption and returns to listening after
  a short, injected 300 ms tail debounce unless a newer assistant delta arrives.
- Peer failure or a realtime error bypasses the debounce and tears down.
- Normal Codex turn events continue concurrently when V3 delegates work.

The speaking indicator is semantic. It does not inspect or expose audio frames.

### Mute

Mute sets the local microphone `MediaStreamTrack.enabled` to `false`. Unmute
sets it back to `true` only for the current active generation. Muting is not
implemented by recording and discarding data after capture. The UI remains
visibly muted, and teardown still stops and releases the track.

### End

Local privacy cleanup comes first:

1. increment/invalidate the active generation;
2. consume any pending permission arm;
3. request WebKit's native microphone-capture mute as defense in depth;
4. disable and stop every local media track in JavaScript;
5. pause and detach remote audio;
6. clear captions and speaking state;
7. enqueue exactly one `thread/realtime/stop` as a cancellable best-effort
   remote cleanup;
8. retain a noncapturing teardown shell until the explicit-stop barrier settles;
9. close the data channel and peer connection, remove handlers, and destroy the
   web view.

Every step is idempotent. End works from permission, connecting, listening,
speaking, muted, and failed states. A remote stop failure does not postpone
local microphone shutdown. Where the WebKit process remains responsive, the
host verifies that its native microphone capture state reaches `.none`; process
termination itself is treated as release plus a voice failure.

If no start request reached the app-server, teardown returns directly to idle.
For a confirmed started session, explicit stop is bounded by an injected
two-second deadline. For a start request that was sent but not yet accepted
when End occurred, the coordinator retains its remote teardown context through
the original 20-second startup deadline. Codex processes per-thread operations
serially, so stop cannot preempt a stalled WebRTC start; it queues behind it.
The client still becomes locally media-safe immediately.

The teardown context accepts late started/error/closed events even though the
WebKit media generation is invalid. A late `started` confirms that the one
already-enqueued stop still needs to drain; its SDP is discarded. Duplicate End
actions never submit a second stop, which prevents extra `requested` closes.
This covers the stop-before-start race without keeping capture alive.

Local peer closure can cause `closed("transport_closed")`, while the later
explicit stop can independently cause `closed("requested")`; neither carries a
session identifier. To prevent either duplicate from contaminating a new
same-thread session, a user-initiated End returns to idle only after the ordered
`requested` close from its explicit stop. Until then, transport-closed,
error, null, and unknown reasons are recorded but do not release the restart
barrier. Sending stop before closing the peer minimizes the duplicate path.

Any well-formed `closed`, including a null or unknown reason, proves remote
closure. Null, unknown, `error`, or an unsolicited `transport_closed` produces
a closed-but-abnormal voice failure rather than `remoteStateUnknown`; the
explicit-stop barrier still drains before retry. If no close arrives by the
applicable deadline, remote state is unknown and a new voice session remains
blocked until app-server reset. At either terminal outcome, the noncapturing
host shell is destroyed.

### External lifecycle

Voice tears down on:

- selected thread change;
- selected folder change;
- app-server disconnect or reconnect;
- WebKit content/media process termination;
- peer connection failure or closure;
- system sleep or session lock;
- application termination.

Wake and reconnect do not restart voice. The user must make another explicit
Start Voice action.

## Concurrency and ownership invariants

1. At most one local voice generation and one app-server realtime session may
   exist.
2. Only `LiveVoiceCoordinator` changes live-voice state or owns the media host.
3. Only `PetSession` selects the thread and interprets normal Codex turns.
4. A local generation token protects every WebKit callback and media
   continuation.
5. App-server realtime events must match the current thread and either the
   active session or its retained remote teardown context; otherwise they are
   ignored as stale.
6. Thread or connection invalidation happens before awaiting teardown.
7. Start response success is never treated as media success.
8. Local media teardown never waits for app-server acknowledgement.
9. Voice failure never disconnects a healthy text app-server merely to simplify
   state, except when the user explicitly reconnects to clear an unknown remote
   realtime state.
10. A voice stop never implies `turn/interrupt`.
11. The ordered app-server event callback never awaits WebKit or another
    app-server request.

The generic app-server request timeout currently shuts down a timed-out
connection. The focused request-timeout policy above preserves that behavior
for existing methods while making realtime start/stop request-local.
Asynchronous negotiation and stop deadlines remain coordinator-owned.

## Security and privacy

### Upstream Codex logging boundary

Stock Codex `0.145.0` prevents Desktop Pet from making an end-to-end
"never written to disk" promise:

- the realtime call path trace-logs the complete offer SDP;
- the sideband path trace-logs complete inbound and outbound text frames,
  including transcript events and output-audio base64;
- the realtime core info-logs parsed non-audio events;
- app-server attaches a local SQLite log layer whose default filter captures
  trace events independently of `RUST_LOG`;
- notification opt-out occurs later, when app-server routes events to this
  JSONL client, so it protects Desktop Pet's transport but not the upstream log
  sink.

`RUST_LOG=warn` suppresses verbose stderr but cannot disable that SQLite layer.
Desktop Pet must not edit or delete rows from Codex's shared state database:
doing so would cross an ownership boundary and could damage other Codex
clients. A strict no-local-persistence release therefore requires an upstream
Codex build/version that redacts these payloads or exposes an audited way to
disable the sink. With stock `0.145.0`, the experimental UI and onboarding must
disclose this local Codex-managed logging.

This caveat does not change the recommended transport. The websocket alternative
passes even more raw audio through application code and still uses the same
Codex logging infrastructure.

### Data boundaries

| Data | Desktop Pet-owned boundary | Desktop Pet persistence | Stock Codex `0.145.0` |
|---|---|---|---|
| Microphone and remote audio | WebRTC/WebKit media host | Never | Realtime sideband logging can include output-audio base64 |
| SDP offer/answer | Voice host, coordinator, app-server request/event | Never | Offer can enter Codex SQLite logs |
| Realtime caption fragments | Coordinator and conversation UI | Never | Events can enter Codex SQLite logs |
| Normal delegated turn data | Existing app-server and `PetSession` path | Existing behavior | Existing thread persistence |
| Approval decisions | Existing native approval UI only | Existing behavior | Existing behavior |
| Character state | Existing semantic snapshot/event bridge | Existing behavior | Not sent |

Desktop Pet itself never writes raw audio, base64 audio, SDP, caption fragments,
or realtime session IDs to `UserDefaults`, files, crash breadcrumbs, logs,
analytics, character messages, or normal response history. Errors are
sanitized to operation and backend message; they do not attach SDP or media
objects.

When V3 delegates recognized speech as work, the resulting ordinary Codex user
input and turn are subject to the existing thread's persistence semantics.
That persistence is requested Codex functionality, not a hidden second
transcript. Onboarding distinguishes normal turn persistence, Codex-managed
diagnostic logging, and Desktop Pet's memory-only captions.

### Capture guarantees

- Capture begins only from an explicit native action.
- The dedicated voice UI and macOS microphone indicator remain visible.
- Mute disables transmission at the source track.
- End stops the source track before any network cleanup.
- Permission is one-shot, generation-bound, main-frame-only, and
  microphone-only.
- The media host has no reusable website data store.
- Desktop Pet never restarts a terminal voice session automatically. Codex
  `0.145.0` may perform bounded internal sideband attachment retries before it
  emits a terminal error. Once the media plane is connected there is no
  sideband-ready signal or client deadline for those internal retries; capture
  remains the visibly active, user-started session until End or a terminal
  error. The retries never grant or restart capture by themselves.

### Approval guarantees

Realtime speech never maps phrases such as "yes," "allow," or "always" to an
approval response. Existing approval cards and reviewer policy remain the only
authority. A voice session may stay active while an approval is pending, but
the user must act through the native approval UI. The status-menu End and Mute
controls remain available if the conversation bubble is collapsed.

## Build and configuration

- Add `NSMicrophoneUsageDescription` to every generated Info.plist build
  configuration with a concise explanation that capture begins only during
  user-started live voice.
- The current target has both App Sandbox and Hardened Runtime audio-input
  enforcement disabled, so no audio-input entitlement is needed today. If App
  Sandbox or Hardened Runtime is enabled for distribution later,
  `com.apple.security.device.audio-input` and its signing configuration become
  release requirements.
- Add the minimal voice HTML/JavaScript files as explicit bundled resources and
  verify them in production resource checks.
- Update the pinned and documented Codex version to `0.145.0`.
- The development machine currently has Codex `0.144.4`; it must be updated
  separately before end-to-end validation. A compile-only or fake-server test
  is not evidence that live `0.145.0` WebRTC works.

## Failure policy

Voice-local failures include:

- microphone denial or unavailable input device;
- invalid or oversized local/remote SDP;
- wrong realtime version;
- negotiation timeout;
- peer connection failure;
- WebKit media-process termination;
- `thread/realtime/error`;
- error close;
- remote close not confirmed after stop.

For each:

- invalidate callbacks;
- release local media immediately;
- show one concise voice error;
- retain the existing text thread and normal turn UI;
- do not have Desktop Pet start another session automatically.

Malformed JSONL, app-server process termination, and ordinary request timeout
retain their existing connection-level behavior. A realtime start/stop timeout
is intentionally request-local. The design does not hide an actual app-server
failure as a voice-only failure.

## Tests

### Protocol and launch

- exact stable `0.145.0` preflight places `--enable realtime_conversation`
  before `app-server --stdio`;
- mismatch, malformed output, timeout, and preflight failure launch the
  unflagged text process;
- initialized/preflight disagreement keeps voice unavailable;
- `0.145.0-alpha`, `0.145.0-dev`, and build-suffixed forms do not pass the
  stable-version gate;
- voice-capable launch overrides inherited `RUST_LOG` with `warn`;
- voice-mode initialize params include `experimentalApi`, preserve MCP form
  capability, and exactly opt out of output-audio deltas;
- text-only fallback initialize params preserve the current nonexperimental
  capability shape;
- start request emits only the approved minimal V3 fields;
- stop request contains only `threadId`;
- local and remote SDP limits reject oversized payloads;
- version parsing enables voice only for exact `0.145.0`;
- mismatched version keeps text connected and reports voice unavailable.

### Event mapping

- valid started, SDP, transcript delta/done, error, and closed events;
- missing or wrongly typed required fields;
- V1/V2/unknown started version;
- selected-thread mismatch;
- unknown transcript role and raw `itemAdded`;
- UTF-8-safe SDP, caption, error, close-reason, session-ID, and role bounds;
- control-character sanitization for user-visible backend strings;
- output-audio notification is neither requested nor mapped;
- recognized malformed realtime notification fails voice without terminating
  the text connection.

### Coordinator state machine

- permission allow, deny, cancel, and stale callback;
- duplicate start suppression;
- stop during permission and every startup milestone;
- cancellation while `getUserMedia` is pending, including immediate track stop
  if its stale promise later resolves;
- hung ICE gathering, offer creation, answer application, and peer connection
  after capture starts;
- response before/after started;
- started followed by SDP and peer connection;
- version mismatch after accepted request;
- asynchronous incompatible configured-voice and nonconversational-mode errors;
- SDP/application/peer failure;
- mute and unmute at the local track;
- transcript coalescing, final replacement, and speaking debounce;
- realtime error and closed in both orders;
- duplicate and repeated End;
- End during an in-flight start, stop-before-start completion, late start
  acceptance drained by the one queued stop, and late stop error after valid
  close;
- stop queued behind a stalled start, with local capture already released;
- duplicate `transport_closed` then `requested` closes, proving only the
  explicit-stop barrier permits same-thread restart;
- null and unknown close reasons become closed-but-abnormal failures;
- cancellation of start/stop tasks prevents their generic timeout from later
  disconnecting text;
- thread/folder change, disconnect, reconnect, sleep, lock, process termination,
  and quit;
- stale generation callbacks ignored;
- no second start until close or app-server reset;
- delegated ordinary turn continuing after voice stops;
- End during an unfinished utterance does not synthesize or persist a client
  transcript tail;
- delegated turns remain non-pet-owned and cannot weaken external-turn stop or
  detailed-tool privacy policy;
- character snapshot truth table: ordinary streaming OR live assistant speech,
  with voice-idle producing no change.

Use an injected clock and fake media host so these tests do not require a
microphone or wall-clock sleeps.

### Fake app-server integration

A scripted transport should model the real asynchronous shape:

1. receive a start request;
2. optionally emit `started` before or after returning `{}`;
3. emit SDP;
4. stream bounded transcript events;
5. emit error or closed.

It must prove that start acceptance alone never activates the UI and that a
voice-specific invalid event does not kill normal text operations.

It also queues a stop response behind the notification whose handler initiates
teardown, proving the reducer returns without deadlocking ordered delivery.
After unavailable voice, permission denial, negotiation failure, media-process
death, normal close, error close, and remote-state-unknown, a text smoke matrix
exercises a pet-owned send/steer/stop, approval response, thread selection, and
reconnect.

### WebKit and JavaScript host

- microphone-only one-shot grant succeeds for the current main document;
- camera, display, combined, subframe, stale, foreign, and unarmed capture fail;
- external navigation, windows, downloads, dialogs, auth, and file selection
  fail;
- audio track and `oai-events` channel exist before offer creation;
- ICE-complete offer reaches native once;
- structured remote answer is applied without source interpolation;
- peer state is generation-bound;
- mute toggles the actual local track;
- native capture mute plus JavaScript teardown reaches WebKit capture state
  `.none`;
- remote video tracks and data-channel messages are discarded without logging
  or buffering, including oversized/flooded messages;
- the transparent host is non-hit-testable and absent from accessibility
  navigation;
- every failure and repeated teardown stops tracks, audio, channel, and peer;
- media-process termination becomes a coordinator failure.

The JavaScript wrapper should keep browser primitives behind a tiny injected
adapter so offer, answer, mute, peer failure, and teardown logic can be tested
without a live backend.

### Privacy, accessibility, and manual release checks

- no raw audio, SDP, ephemeral caption, or realtime identifier appears in
  Desktop Pet preferences, local response history, logs, or character messages;
- an ordinary voice-delegated Codex turn may appear only through the existing
  Codex thread persistence path;
- stock `0.145.0` Codex SQLite logging is reproduced and documented so the
  release disclosure cannot regress into an absolute privacy claim;
- captions remain bounded under long or malformed streams;
- controls have keyboard behavior and meaningful accessibility labels;
- only final captions are announced;
- Reduced Motion does not create high-frequency decorative animation.

Manual testing on a real macOS device covers:

- built-in microphone and speaker;
- wired headset and Bluetooth routes when available;
- permission allow, denial, and later recovery;
- acoustic echo cancellation and barge-in;
- network loss;
- sleep, wake, lock, and unlock;
- quit during permission, connecting, listening, speaking, and stopping;
- thread and folder changes;
- delegated work status and native approvals, without pet-owned transcript/tool
  detail leakage;
- the `call_id_not_found` upstream failure;
- representative Codex SQLite log growth and the accuracy of the privacy
  disclosure;
- Instruments checks for leaked web views, tracks, peer connections, tasks, and
  excessive idle energy.

## Release gates

Live voice may ship as experimental only when:

- all automated protocol, coordinator, policy, and privacy tests pass;
- the app is built and manually exercised with the exact Codex `0.145.0`
  runtime;
- local teardown precedes network cleanup and no exit path returns to idle while
  WebKit still reports microphone capture;
- text remains usable after supported voice-local failures;
- V3 delegation reaches existing thread activity and native approval handling
  without duplicate turns or false pet ownership;
- no voice-sensitive data is persisted or logged by Desktop Pet;
- the release explicitly accepts/discloses stock Codex's local SQLite logging,
  or uses an audited upstream build that redacts/disables it;
- the known upstream backend behavior is either working for the release
  environment or produces the designed bounded failure.

If the upstream WebRTC path remains broadly unavailable, the implementation can
remain behind its experimental availability gate. The fallback is ordinary text
mode, not a rushed second audio transport.

## Design quality assessment

This design is minimal in surface area but not in lifecycle discipline. It adds
one protocol subset, one coordinator, one disposable media host, one mic
control, and semantic character state. It deliberately relies on the existing
app-server, selected thread, event delivery, approval UI, and character
reduction rather than reproducing them.

Its main complexity is essential: media permission, two asynchronous transports,
and notifications without a session identifier require explicit state,
generation filtering, bounded inputs, and local-first teardown. Removing those
controls would make the implementation shorter but materially less private and
reliable. Adding model/voice knobs, native audio, raw realtime items, persistence,
or automatic recovery would increase policy and failure surface without being
necessary for the approved experience.
