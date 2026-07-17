# Desktop VRM Character Integration Design

**Status:** Approved

**Date:** 2026-07-16

## Summary

Desktop Pet will replace its collapsed paw launcher with an always-present VRM character rendered by the proven Three.js proof of concept. Swift, AppKit, and `PetSession` remain authoritative for application state, security-sensitive actions, persistence, and window management. A hardened local `WKWebView` is only a presentation process: it receives bounded semantic state and chooses how the character expresses that state.

The character and control panel use separate coordinated windows. The character remains visible and animated while the existing SwiftUI panel opens beside it. Renderer failure never prevents the user from operating Codex through the native panel.

## Current Baseline

The native app already has a clean three-layer architecture:

1. `ProcessRPCTransport` owns the Codex subprocess and bounded JSONL transport.
2. `CodexAppServer` maps JSON-RPC into typed operations and events.
3. `PetSession` owns user-visible task, turn, request, health, and persistence state.

The current `PetPanelController` hosts one floating `NSPanel` that is either a 64-by-64 paw or a 376-by-640 control panel.

`Character/` is a standalone Vite/TypeScript proof of concept using pinned versions of Three.js, `@pixiv/three-vrm`, and `@pixiv/three-vrm-animation`. It already provides:

- Two locally stored VRM avatars.
- Six locally stored VRMA motions.
- Promise-cached motion loading.
- Race-safe avatar replacement.
- Animation crossfades and one-shot return behavior.
- Deep disposal and renderer teardown.
- Transparent WebGL rendering and camera framing.
- Tests for the catalog, repository, controller, camera, and playback adapter.

At the start of this design, all 25 Character tests, the TypeScript type-check, the Vite production build, and all 128 Swift tests pass.

## Goals

- Make the real character the app's persistent desktop presence.
- Express Codex health, work, attention, completion, interruption, and errors coherently.
- Add restrained ambient behavior that feels alive without becoming distracting.
- Keep the native control panel fully available while the character remains visible.
- Reuse the working VRM/VRMA implementation instead of recreating it natively.
- Keep runtime CPU, GPU, memory, storage, and bridge traffic bounded.
- Operate entirely from bundled local resources without a localhost server.
- Prevent prompts, responses, paths, commands, approval details, and credentials from entering the renderer.
- Recover gracefully from asset, WebGL, and WebKit failures.
- Preserve all existing Codex behavior and approval boundaries.

## Non-goals

- Rewriting VRM rendering in SceneKit or RealityKit.
- Moving the SwiftUI control panel into web content.
- Speech synthesis, microphone input, lip-sync from audio, or camera access.
- A general plugin system for arbitrary characters or behaviors.
- Physics interaction with arbitrary desktop windows.
- Per-pixel click-through implemented with global event monitoring, synthetic clicks, or GPU alpha readback.
- Downloading models, motions, scripts, or configuration at runtime.
- Exposing approvals or other security-sensitive actions directly on the character.

## Architectural Decision

Use a native two-window shell with a local embedded web renderer.

```text
Codex app-server
      |
      v
  PetSession  --------------------------+
      |                                 |
      v                                 v
CharacterStateAdapter              SwiftUI PetPanel
      |
      v
CharacterCoordinator
      |
      +--> CharacterPanel --> CharacterWebViewHost --> CharacterRuntime
      |
      +--> PetPanelController
      |
      +--> StatusItemController
```

The design rejects two alternatives:

- A native renderer would require reimplementing VRM materials, expressions, look-at behavior, spring bones, VRMA conversion, and disposal. It discards the strongest existing code for little user-visible gain.
- A single expanding window is superficially smaller but hides the character during interaction, forces continual WebGL resizing, and feels like a launcher instead of a persistent companion.

## Native Components

### `CharacterCoordinator`

The coordinator owns the feature lifetime. It creates the character panel, control panel, status item, state adapter, and renderer host after app launch. It coordinates visibility and positioning but does not interpret VRM animations.

Responsibilities:

- Keep the character panel alive for the application lifetime.
- Open, close, and anchor the native control panel.
- Apply character size and click-through preferences.
- Forward semantic state and events to a ready renderer.
- Pause or resume rendering based on window visibility, occlusion, and power policy.
- Restore once after WebKit process termination, then fall back natively.
- Dispose bridge handlers and renderer resources during application termination.

### `CharacterStateAdapter`

The adapter is the only component that translates `PetSession` into character semantics. It prevents character concerns from spreading through the transport or session layers.

It emits two channels:

- `CharacterSnapshot` for lasting, replaceable state.
- `CharacterEvent` for sequenced, one-time reactions.

The adapter derives modes from the existing `PetHealthState`. It remembers turn ownership and start time while a turn is active, then uses the active-to-inactive transition and terminal status to emit completion exactly once. It also remembers seen pending-request IDs so repeated publications do not repeat attention reactions. A response-text change while a pet-owned turn is active sets `isStreaming` and clears it after 700 milliseconds without another delta. `PetSession` maintains a presentation-neutral `activeToolCount` from item IDs in start/completion events; raw item payloads remain private to the session. That count is cleared on turn completion, disconnect, and task replacement.

Unit tests construct the adapter from a small input protocol and value snapshots. The adapter does not depend directly on WebKit or AppKit.

### `CharacterPanelController`

The character uses a transparent, borderless, nonactivating `NSPanel` with the same all-Spaces and full-screen-auxiliary behavior as the current panel. It is tightly cropped around the avatar, has no rectangular window shadow, and never becomes the main application window. The host uses public transparency controls only: clear AppKit/layer backgrounds, a clear `underPageBackgroundColor`, and transparent HTML, body, and canvas styling. It does not depend on private `drawsBackground` key-value coding.

The controller owns:

- Three fixed scale choices: small, medium, and large.
- Dragging and click-versus-drag threshold handling.
- Native accessibility label and help text.
- Display-aware, normalized position persistence.
- Visible-frame clamping after display changes.
- A transparent native interaction view above the WebView.

The interaction view handles clicks, dragging, hover tracking, and the native context menu. The WebView itself does not own user input. Normalized hover coordinates are forwarded at no more than 30 updates per second and only while the pointer is inside the character window.

### `PetPanelController`

The existing 376-by-640 SwiftUI panel remains native. It no longer renders a collapsed paw. Hiding the panel orders it out; showing it places it beside the character without recreating either window.

The panel is placed on the side with the most available space, separated by a small fixed gap, and clamped vertically into the display's visible frame. If the character moves while the panel is open, the panel follows. A pending approval or input request opens and raises the panel without taking keyboard focus unexpectedly.

The persisted `pet.isCollapsed` key is retained for compatibility, and the coordinator treats it as the inverse of panel visibility. The existing saved raw origin is accepted once as a migration source for the character and then replaced by display-aware normalized position data.

### `StatusItemController`

Because the app is an accessory application with no Dock icon, click-through mode needs a guaranteed recovery path. A minimal native menu-bar item provides:

- Open Panel.
- Click Through.
- Pause Animations.
- Reduce Motion.
- Character and Size submenus.
- Reset Position.
- Quit.

The character's right-click menu exposes the same focused subset. No approval action is offered by either menu.

## Web Components

### `CharacterRuntime`

`CharacterRuntime` is the production entry point and stable command surface. It owns initialization, the current snapshot revision, the highest accepted event sequence, and teardown. It composes the existing repository, renderer, playback adapter, animation controller, and the new behavior director.

The proof-of-concept controls remain available through a separate development bootstrap. Production HTML contains only the transparent viewport and a minimal nonvisual fallback status node.

### `BehaviorDirector`

The director converts semantic state into base motion, expressions, look-at policy, ambient behavior, and transient reactions. It depends on a narrow playback interface rather than Three.js classes, allowing deterministic unit tests.

It applies this priority order:

```text
suspended or reduced-motion policy
  > approval, input, attention, or error
  > working and streaming
  > explicit transient reaction
  > ambient behavior
```

Only one transient reaction may play and one may be pending. A higher-priority event replaces a lower-priority pending event. Superseded generations cannot complete into a new state. The queue is therefore constant-space under rapid Codex activity.

### Existing renderer and animation components

The current components remain focused:

- `AssetRepository` loads and validates local avatars and motions.
- `AnimationController` owns avatar switching, mixers, actions, fades, and disposal.
- `CharacterRenderer` owns scene, camera, lights, WebGL renderer, and the adaptive frame loop.
- `threeVrmPlayback` owns VRMA-to-clip conversion and VRM-specific playback adapters.

On avatar load, the implementation applies supported `VRMUtils` cleanup for unnecessary vertices and joints before mixer creation. It disables frustum culling for the animated avatar, adds the official look-at quaternion proxy where required, and arbitrates animated look-at versus procedural gaze explicitly. `vrm.update(delta)` remains part of every active update tick so expressions, constraints, spring bones, and materials stay correct.

## Bridge Protocol

The bridge is local, versioned, allowlisted, and deliberately smaller than the application model.

Conceptual payloads:

```text
CharacterSnapshot
  protocolVersion: 1
  revision: canonical UInt64 decimal string
  mode: offline | connecting | needsFolder | ready | working |
        needsApproval | needsInput | needsAttention | unknown | error
  isStreaming: Bool
  hasActiveTool: Bool
  reducedMotion: Bool
  renderPolicy: active | idle | suspended
  avatar: female | male
  scale: small | medium | large
  panelSide: left | right | null

CharacterEvent
  protocolVersion: 1
  sequence: canonical UInt64 decimal string
  kind: turnCompleted | turnInterrupted | turnFailed | requestArrived |
        explicitCelebration
  importance: ambient | normal | attention | critical
```

Swift-to-JavaScript commands:

- `setSnapshot(snapshot)`
- `dispatchEvent(event)`
- `setPointer(normalizedPointOrNull)`
- `dispose()`

JavaScript-to-Swift messages:

- `ready(runtimeID, protocolVersion)`
- `loadFailed(category, boundedMessage)`
- `contextLost()`
- `contextRestored()`
- `reactionCompleted(sequence)`

Swift calls a fixed function body through `callAsyncJavaScript` with supported property-list argument values. It never interpolates payload text into source code. Incoming messages are accepted only from the main frame, expected content world, expected local page, and known handler. Types, version, string lengths, and numeric bounds are validated before use.

The native adapter queues no historical one-shot events for a newly created web runtime. On each `ready` handshake it sends the current snapshot and starts delivery from the current native sequence. Persistent attention survives through the snapshot; stale nods, failures, and dances do not replay after a reload. Within one runtime, the highest accepted sequence makes duplicate delivery idempotent.

## State and Reaction Design

| Native state | Persistent presentation | Entry or terminal reaction |
| --- | --- | --- |
| Offline | Quiet, subdued idle | Small settling motion |
| Connecting | Alert idle and searching gaze | Thoughtful nod |
| Needs folder | Relaxed attentive idle | Look toward the panel |
| Ready | Neutral breathing, blinking, occasional gaze | None |
| Working | Focused/thinking loop | Subtle start acknowledgment |
| Streaming | Talking loop or focused loop with speech expressions | None |
| Needs approval | Attention pose directed toward the panel | One attention gesture |
| Needs input | Attention pose directed toward the user | One attention gesture |
| Needs attention | Stronger attention pose | One attention gesture |
| Completed | Return to ready | Nod or eligible rare celebration |
| Interrupted | Neutral recovery | Head shake |
| Error | Subdued idle and concerned expression | Head shake once |
| Unknown | Neutral idle | None |

Completion reactions follow one general policy rather than special cases. A successful pet-owned turn lasting at least 20 seconds is eligible for a dance if no dance has played during the previous 15 minutes; otherwise it receives a nod. The two dance motions alternate when eligible. External-turn completion receives only a subtle nod. No dance is triggered by a timer, ordinary tool completion, approval, or error.

Ambient life comes from bounded procedural behavior:

- Natural blinking with a randomized interval inside a fixed range.
- Eased eye and small head tracking near the local pointer.
- Occasional gaze shifts after a longer unattended interval.
- Breathing and weight movement from the base motion.
- Small expression changes that always return to neutral.
- Spring-bone motion provided by the avatar.

Ambient timers are canceled on suspension and recreated from neutral on resume. Randomness is injectable or seeded in tests. Reduced Motion disables dances, large body/head gestures, and pointer following while retaining a static pose, restrained blinking, and clear expressions.

## Animation Asset Policy

The production catalog stays intentionally small:

- Persistent: neutral idle, focused/thinking, and talking.
- Functional one-shots: nod, head shake, and attention.
- Optional celebration: the two existing dances.

The existing idle, nod, head-shake, talking, and dance files remain candidates. A persistent catalog entry must pass an automated structural check and a manual seamless-loop review. No dedicated focused/thinking VRMA is currently available, so `standing_idle.vrma` is the explicit temporary focused presentation and is recorded as a placeholder in the catalog. Replacing it later changes only the catalog mapping. The current talking motion is used only if it passes the manual seamless-loop review; otherwise streaming uses standing idle with bounded speech-expression pulses until a loopable talking asset replaces it. A dedicated attention asset is optional because the thoughtful nod plus directed gaze satisfies the initial attention behavior cleanly.

No controller logic is added for a single malformed asset. Invalid assets fail catalog validation and are replaced or excluded.

## Interaction Design

- Single click opens or closes the control panel.
- Drag moves the character, with the open panel following.
- Hover enables restrained local eye contact.
- Right-click opens the native character menu.
- Approval and input continue exclusively inside the SwiftUI request cards.

The click and drag recognizer uses a small movement threshold so opening the panel never occurs at the end of a real drag. The character panel stays tightly cropped to reduce transparent interception.

Transparent `WKWebView` windows still have rectangular event bounds. The design does not attempt brittle per-pixel forwarding. Click Through sets `ignoresMouseEvents` for the entire character panel. The status item remains interactive so the mode can always be reversed. Pending approval or input may still open the separate native control panel while click-through is active.

## Accessibility

- The interaction view exposes a native accessibility role, label, state description, and Open action.
- The status label mirrors the same semantic health state as the SwiftUI panel.
- Reduce Motion is read from the system and can also be forced through app preferences.
- Hover is decorative; no function requires hover discovery.
- Panel controls remain keyboard and VoiceOver accessible.
- Character size uses three stable choices rather than arbitrary resizing.
- Renderer failure exposes the current native paw/status fallback with the same Open action.

## Performance and Lifecycle

The renderer remains initialized while the app is running, but its update cadence is adaptive:

- Up to 60 FPS during direct interaction and short animation transitions.
- 30 FPS during normal visible animation.
- 15 FPS after prolonged visible idleness or while Low Power Mode is enabled.
- Fully stopped while the character window is hidden, completely occluded, the display is asleep, animations are paused, or the app is terminating.

Resume resets the clock and spring-bone state rather than applying a large accumulated delta. Frame deltas remain capped defensively.

Additional limits:

- Request a low-power WebGL context.
- Cap pixel ratio between 1.5 and 2 based on scale and display density.
- Keep only one parsed avatar and one mixer resident.
- Load the roughly 1.2 MB motion catalog once.
- Deep-dispose the previous avatar's geometry, materials, textures, clips, and mixer state.
- Remove bridge handlers and stop the animation loop on teardown.
- Do not recreate the WebView when the control panel opens or closes.

Window-level occlusion state is authoritative for suspension. Page visibility is a secondary signal. A completely transparent window can still be reported visible by AppKit, so explicit panel visibility and pause settings also participate in the render policy.

## Security and Privacy

The renderer receives semantic presentation data only. It never receives:

- Prompt or response text.
- Tool command or output details.
- Folder or file paths.
- Approval contents or decisions.
- Model configuration, credentials, environment variables, or protocol traffic.

The WebView configuration uses:

- `loadFileURL(_:allowingReadAccessTo:)` with read access restricted to the bundled Character resource directory.
- A nonpersistent `WKWebsiteDataStore`.
- A navigation delegate that permits the initial local document and its local subresources but rejects HTTP, HTTPS, new-window navigation, downloads, and unexpected file paths.
- A restrictive content security policy that disables network connections and remote scripts.
- No media capture, geolocation, notifications, clipboard bridge, or arbitrary file chooser.
- Release Web Inspector disabled.
- No localhost server or custom network listener.

Renderer error strings sent to Swift are category-based and length-bounded. They cannot contain application data because the renderer never receives that data.

## Failure Handling

Failures remain inside the presentation layer:

1. An avatar switch is transactional. A failed candidate is disposed and the previous valid avatar continues.
2. A missing or invalid required initial asset produces a bounded error and activates the native fallback.
3. WebGL context loss stops updates and notifies Swift. A successful restoration rebuilds renderer-owned GPU state and resends the current snapshot.
4. Web content process termination permits one controlled WebView recreation. The recovery budget resets only after the replacement remains ready for 30 seconds, or after explicit Retry.
5. Failure before a successful handshake, or another termination during the same recovery epoch, leaves the native fallback active until explicit Retry or app restart.
6. JavaScript bridge rejection records a bounded diagnostic and resynchronizes with the latest snapshot; it never mutates `PetSession`.
7. The SwiftUI panel, status item, Codex subprocess, and pending approval cards continue working in every renderer failure mode.

There is no automatic infinite reload loop and no repeated animation event replay during recovery.

## Asset Packaging and Build

`Character/src`, `Character/public`, `Character/package.json`, and `Character/package-lock.json` remain the tracked sources of truth. `Character/dist`, `node_modules`, and generated resource staging remain ignored.

The production build adds a dedicated Vite entry and uses a relative base URL. An Xcode run-script phase invokes the already-installed, lockfile-pinned local build tools and writes to a declared Derived Data output directory. It then copies that output once into `Contents/Resources/Character` before final bundle validation.

The build phase:

- Never runs `npm install` or `npm ci` and never accesses the network.
- Invokes tools through the repository's `Character/node_modules` rather than assuming a GUI Xcode `PATH`.
- Fails early with the exact bootstrap instruction `cd Character && npm ci` if dependencies are absent.
- Declares source, catalog, package, model, and motion inputs plus output and stamp paths for incremental builds.
- Includes production HTML, minified JavaScript/CSS, two models, and the motion catalog exactly once.
- Excludes TypeScript sources, source maps, tests, development controls, and `node_modules` from the app bundle.
- Rejects remote references in executable HTML, JavaScript, and CSS. Byte-identical VRM binaries retain inert license/source metadata, including source URLs; CSP, denied navigation, and file-scoped read access prevent runtime network use.

The expected asset-dominated app increase is about 34 MB. Compiled JavaScript and CSS are approximately 1 MB uncompressed and do not justify dynamic chunk loading for this local single-view runtime.

## Testing Strategy

### Swift unit tests

- Every `PetHealthState` to `CharacterMode` mapping.
- Streaming debounce and active-tool tracking resets.
- Turn and request events emit exactly once.
- Snapshot revisions and event sequences are monotonic.
- Bridge message validation rejects wrong frames, origins, versions, types, and bounds.
- Panel side selection, clamping, normalized persistence, migration, and multi-display changes.
- Click-versus-drag threshold and click-through recovery.
- Occlusion and pause policies.
- One-reload recovery budget and native fallback.
- No renderer payload contains task content fields.

### TypeScript unit tests

- Behavior priority, interruption, one-pending-event limit, and cancellation generations.
- Duplicate and stale event rejection.
- Base-state and reaction mappings.
- Dance eligibility and cooldown.
- Reduced Motion behavior.
- Ambient scheduler bounds and deterministic injected randomness.
- Suspend/resume clock reset.
- Context-loss lifecycle.
- Transactional avatar switching and complete disposal.
- Required persistent-clip structural validation.

### Integration and release checks

- Load the packaged page from a local file with networking unavailable.
- Complete `ready`, send a snapshot, dispatch an event, and receive completion.
- Reject external navigation and new-window requests.
- Terminate the Web content process and verify one recovery followed by fallback.
- Run all Swift tests, static analysis, and a release build.
- Run Character tests, TypeScript type-check, and the production build.
- Inspect the final app resources for duplicate models, sources, source maps, and development files.

### Manual verification

- Character remains visible while the panel opens and while Codex works.
- Click, drag, hover, context menu, status item, scale, and click-through work across displays and Spaces.
- Approval/input opens the panel without granting or denying anything automatically.
- VoiceOver, keyboard access, Reduce Motion, and fallback remain usable.
- Instruments shows idle CPU in the low single digits on the supported development Mac.
- Rendering stops when occluded or paused.
- Memory reaches a stable plateau during at least 20 avatar switches and 100 mixed reactions; it must not grow monotonically after settling.

## Acceptance Criteria

The integration is complete when all of the following are true:

1. The real VRM character replaces the collapsed paw and remains visible while the control panel is open.
2. The character and control panel are separate coordinated windows with robust multi-display positioning.
3. Codex states produce the approved persistent behaviors and each semantic event produces at most one reaction.
4. The required neutral and streaming presentations pass animation validation, and the focused presentation is explicitly recorded as a standing-idle placeholder until its dedicated VRMA is supplied.
5. Click, drag, hover, native menus, three sizes, status-item recovery, and click-through work as specified.
6. Pending approvals and inputs remain exclusively actionable in the native panel.
7. The renderer operates entirely offline and receives no task content or security-sensitive data.
8. Hidden or occluded rendering stops, runtime resource use stabilizes under soak testing, and replaced avatars are fully disposed.
9. Asset, WebGL, or WebKit failure cannot break the native panel or Codex session and cannot create an infinite reload loop.
10. The final app bundle contains one production Character resource tree without development dependencies or duplicate assets.
11. All existing and new Swift and Character tests, static analysis, type-checking, and release builds pass.
12. A clean checkout builds reproducibly after the explicit `npm ci` dependency bootstrap.

## References

- [Apple: WKWebView local file loading and scoped read access](https://developer.apple.com/documentation/webkit/wkwebview/loadfileurl(_:allowingreadaccessto:))
- [Apple: WKWebsiteDataStore and nonpersistent storage](https://developer.apple.com/documentation/webkit/wkwebsitedatastore)
- [Apple: callAsyncJavaScript with typed arguments](https://developer.apple.com/documentation/webkit/wkwebview/callasyncjavascript(_:arguments:in:contentworld:))
- [Apple: NSWindow occlusion changes](https://developer.apple.com/documentation/appkit/nswindow/didchangeocclusionstatenotification)
- [Three.js: WebGLRenderer implementation and disposal](https://github.com/mrdoob/three.js/blob/dev/src/renderers/WebGLRenderer.js)
- [Three.js: disposing scene resources](https://github.com/mrdoob/three.js/blob/dev/manual/en/introduction/How-to-dispose-of-objects.html)
- [three-vrm: VRM animation loading, optimization, look-at proxy, and disposal example](https://github.com/pixiv/three-vrm/blob/dev/packages/three-vrm-animation/examples/dnd.html)
