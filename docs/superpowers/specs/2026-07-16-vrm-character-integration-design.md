# Living VRM Desktop Character Design

**Status:** Approved design

**Date:** 2026-07-16

## Summary

Desktop Pet will replace its collapsed paw icon with an always-visible, anchored VRM character. The existing Codex interface remains native SwiftUI and opens as a separate panel attached to the character. A bundled Three.js renderer runs inside a transparent `WKWebView`, while Swift owns application meaning, speech bubbles, pointer interaction, accessibility, window management, and all security-sensitive controls.

The character is intentionally expressive and chatty. It reacts to Codex state, streams concise response previews, reports tool activity, follows the pointer naturally, blinks, changes expression, and performs short reactions. It remains user-positioned rather than roaming autonomously.

## Goals

- Make the VRM character the persistent desktop presence instead of the paw icon.
- Reuse the working Three.js, `@pixiv/three-vrm`, and VRMA proof of concept.
- Make the character feel alive through layered body motion, facial expression, gaze, timing, speech, and direct interaction.
- Keep the Codex interface, approval flows, and transcript presentation native and accessible.
- Keep the renderer offline, bounded, recoverable, and independent from Codex correctness.
- Preserve the current minimal persistence model and avoid a second transcript or behavior database.
- Keep CPU, GPU, memory, and app payload measurable and controlled.

## Non-goals

- Autonomous roaming across displays or interaction with arbitrary application windows.
- Voice synthesis, microphone input, or audio lip synchronization.
- Rendering the Codex control interface in HTML.
- Letting web content approve requests, run commands, open arbitrary URLs, or receive raw prompts and approval details.
- Replacing the VRM renderer with SceneKit, RealityKit, or custom Metal code.
- Generating extra LLM calls for personality text, summaries, or animation selection.
- Persisting speech history, response history, animation history, or renderer diagnostics.

## Product decisions

- The character is always visible while the application is running.
- The character is anchored, draggable, and position-persistent; it does not wander.
- The character uses a tight interactive rectangular window. A context-menu setting may temporarily make it click-through.
- A single click toggles the attached Codex panel. A drag moves the character without toggling the panel.
- The character is chatty and expressive, but speech is concise, coalesced, and rate-limited.
- The balanced footprint is preferred: a bundled `WKWebView` is acceptable, but Node and a local web server are build-time-only concerns and never ship as runtime services.
- Both existing female and male VRM 1.0 avatars remain selectable.

## Current baseline

The Character proof of concept uses:

- Three.js `0.180.0`.
- `@pixiv/three-vrm` and `@pixiv/three-vrm-animation` `3.5.5`.
- Vite `8.1.4`, TypeScript `6.0.3`, and Vitest `4.1.10`.
- Two VRM 1.0 avatars, each approximately 30,000 triangles.
- Six VRMA 1.0 motions: standing idle, talking, nod, shake, and two long dances.
- About 34.8 MB of models and motions.
- A 760 KB minified JavaScript bundle, approximately 191 KB compressed.

The proof of concept already separates asset loading, animation arbitration, VRMA clip creation, camera framing, rendering, and disposal. It passes 25 TypeScript tests and retains the current avatar if a replacement fails.

## System architecture

`DesktopPetAppDelegate` creates three long-lived objects:

1. `PetSession`, which remains the sole Codex domain and session owner.
2. `CharacterBehaviorCoordinator`, which converts immutable session presentation snapshots into character intent, reactions, and native speech state.
3. `CompanionWindowController`, which owns and coordinates the character and Codex panels.

The data flow is:

```text
PetSession
  -> CharacterSourceSnapshot
  -> CharacterBehaviorCoordinator
  -> CharacterIntent + SpeechBubbleState
  -> CharacterBridge diff
  -> TypeScript CharacterRuntime
  -> body animation + expression + gaze + render
```

`PetSession` does not gain character-specific state or a second event stream. A `CharacterSourceSnapshot` reads its existing public presentation state: connection and health, selection generation, turn activity and ownership, response text, tool activity, pending requests, and visible errors. The coordinator diffs each immutable snapshot against the previous snapshot. Persistent fields select the base behavior; deltas create transient reactions and speech updates.

## Window composition

### Character panel

- A borderless, transparent, floating `NSPanel`, approximately 240 by 360 points by default.
- Joins all Spaces and full-screen auxiliary spaces, matching the current application behavior.
- Remains anchored where the user places it and restores its position at launch.
- Clamps every restored, resized, and dragged frame to an active screen's `visibleFrame`.
- Contains a render-only `WKWebView` plus a native SwiftUI overlay.
- The SwiftUI overlay owns pointer tracking, drag recognition, click recognition, speech bubbles, fallback rendering, status, context menus, and accessibility.
- The WebView never owns window dragging or application controls.

### Codex panel

- Retains the current 376 by 640 point SwiftUI interface and approval cards.
- Opens next to the character on the side with sufficient visible screen space.
- Reattaches and clamps after character movement, display changes, and screen removal.
- May be hidden while actionable speech remains visible; approvals still require opening the native panel.
- Reuses the existing persisted collapsed flag as “controls hidden,” avoiding a second visibility preference.

### Interaction

- Hover updates the gaze target and produces a restrained acknowledgement.
- Single-click toggles the Codex panel.
- Dragging beyond the system drag threshold moves the character and suppresses click behavior.
- A small repeated-stroke gesture without displacement is interpreted as petting and triggers a short pleased reaction.
- Right-click provides avatar, size, speech visibility, quiet mode, playful animation, click-through mode, and quit actions.
- Clicking a speech bubble opens the Codex panel at the relevant response or pending request.
- Long dance motions are available only through deliberate playful actions.

## Web runtime and bridge

The production web entry point removes the POC controls and exposes one runtime object. The existing `AssetRepository`, animation controller, camera framing, playback adapter, and renderer remain focused TypeScript units.

The bridge protocol begins at version `1` and supports these Swift-to-JavaScript operations:

- `configure`: avatar, Reduce Motion, maximum pixel ratio, and protocol version.
- `setIntent`: base behavior, mood, speaking flag, and attention condition.
- `react`: a transient reaction identifier and monotonic sequence number.
- `setAttentionTarget`: normalized pointer coordinates and whether attention is active.
- `setVisibility`: whether rendering should run.
- `dispose`: terminal teardown.

JavaScript sends only:

- `ready`: protocol version and supported capabilities.
- `error`: bounded code, message, and recoverability.
- `metrics`: Debug-only renderer counters for profiling.

Swift calls JavaScript with typed `callAsyncJavaScript` arguments rather than interpolating values into source strings. Both sides reject unsupported protocol versions, unknown required fields, invalid enum values, non-finite coordinates, and oversized messages.

Until `ready` arrives, the bridge retains only the latest configuration, intent, attention, and visibility values. It does not queue obsolete state transitions. Reactions generated before readiness are discarded because replaying old reactions would misrepresent the current session.

## Behavior model

The behavior model is layered rather than a combinatorial state enum.

### Base intent

- `offline`
- `connecting`
- `ready`
- `working`
- `speaking`
- `waitingForApproval`
- `waitingForInput`
- `error`

### Mood

- `neutral`
- `curious`
- `focused`
- `pleased`
- `concerned`
- `surprised`

### Transient reaction

- `greeting`
- `acknowledge`
- `success`
- `rejection`
- `interruption`
- `click`
- `pet`
- `playfulDanceArms`
- `playfulDanceSnake`

### Attention target

- Neutral forward gaze.
- Global cursor projected into normalized character-panel coordinates.
- Attached Codex panel.
- Active speech bubble.

The coordinator applies priority in this order:

1. Error or actionable attention.
2. Direct user reaction.
3. Completion, rejection, or interruption reaction.
4. Active work or speaking.
5. Ambient idle.

Transient reactions overlay the base intent and return to it. A click may animate the character but cannot dismiss the persistent visual state or native bubble for an unresolved approval, question, or error. Newer reactions replace stale queued reactions rather than creating an unbounded animation backlog.

### Codex mapping

| Codex condition | Persistent performance | Mood or reaction |
| --- | --- | --- |
| Offline | Quiet standing idle | Concerned |
| Connection or selection transition | Standing idle with active gaze | Curious |
| Ready | Standing idle | Relaxed neutral |
| Active turn before response text | Focused idle | Focused |
| Streaming response | Talking loop | Speaking cadence |
| Tool activity | Focused idle | Glance toward activity bubble |
| Approval required | Alert idle | Surprised, persistent attention |
| Input required | Attentive idle | Curious, persistent attention |
| Successful completion | Return to idle | Pleased plus short nod |
| Interrupted or rejected | Return to idle | Short head shake |
| Error | Quiet idle | Concerned or sad |

## Animation and procedural life

The renderer separates body motion from procedural facial control.

- Body VRMA clips contribute humanoid translation and rotation tracks.
- The procedural expression layer exclusively owns blink, emotion, and viseme weights for the initial release.
- Mixer updates run before procedural expression and gaze updates; `vrm.update(delta)` runs last so look-at, constraints, spring bones, expressions, and materials update in library order.
- Future authored facial tracks require an explicit per-motion expression policy. They are not mixed implicitly with procedural expressions.

Procedural life includes:

- Randomized natural blink intervals with a rare double blink.
- Smooth, damped, angle-limited gaze toward the global cursor.
- Periodic gaze disengagement and small saccades so the character does not stare mechanically.
- Damped expression blending instead of snapping.
- Lightweight viseme cadence while response text streams; no audio synthesis is implied.
- Existing VRM spring-bone movement for hair and clothing.
- Small head and gaze variations during idle instead of constant large body motions.

The initial motion roles are:

- `standing_idle`: persistent default.
- `talking`: persistent only while response content is actively streaming, after validating the loop seam.
- `thoughtful_head_nod`: short success or acknowledgement reaction.
- `thoughtful_head_shake`: short interruption or rejection reaction.
- Both hip-hop dances: deliberate user-triggered playful actions only.

A new thinking loop is not required for the first integration. It is added only if focused gaze, expression, and the standing idle clip fail visual acceptance testing.

## Speech and personality

Speech is native SwiftUI and derives only from existing Codex state and content. It never makes an extra model request.

### Message classes

- **Actionable:** approval, structured question, permission request, or elicitation. Remains until resolved.
- **Error:** visible session or renderer failure. Remains until superseded or cleared.
- **Conversational:** coalesced preview of streaming response text.
- **Activity:** concise deduplicated tool progress.
- **Ambient:** greeting, acknowledgement, completion, interruption, or playful reaction.

Priority is actionable, error, conversational, activity, then ambient.

Conversational updates wait for a complete clause or approximately 500 milliseconds of stable text. A bubble shows at most three lines and never attempts to reproduce the entire response. Normal bubbles remain visible for three to eight seconds based on content length. Tool activity is deduplicated by stable activity identity and rate-limited so rapid notifications do not flicker. Actionable bubbles remain visible until the corresponding request resolves.

Approvals and denials never appear as one-click bubble actions. Selecting an actionable bubble opens the full native request card with its existing context and safeguards.

The context menu provides:

- Show or hide response previews.
- Quiet mode for one hour.
- Disable all non-actionable bubbles.

No speech text, speech queue, or speech timing is persisted.

## Renderer lifecycle and performance

- Load only the selected avatar; never keep both avatars resident.
- Cache the shared motion catalog once per runtime.
- Apply the supported VRM utilities for unnecessary vertices and joints and validated skeleton or morph consolidation before playback.
- Dispose old mixer actions, listeners, scene membership, geometry, materials, and textures exactly once after a successful avatar replacement.
- Retain the current avatar if a requested replacement fails.
- Cap device pixel ratio at `1.5`.
- Render at 30 FPS normally and allow 60 FPS only briefly during direct interaction.
- Stop the animation loop when the panel is occluded, the display sleeps, or teardown begins.
- Reset the renderer clock on resume and cap maximum frame delta at `0.1` seconds.
- Do not add shadows, environment maps, post-processing, an additional renderer, or physics beyond VRM spring bones.

Release gates are:

- Character payload below 25 MB before external distribution.
- Averaged idle CPU below 5% on baseline Apple Silicon hardware.
- No sustained GPU work while the character panel is occluded.
- No retained-memory growth across twenty alternating avatar switches.
- Each immutable asset loaded at most once during a page lifetime unless an avatar is intentionally reloaded after disposal.

The current source VRM files remain immutable. Distribution optimization uses a deterministic offline pipeline, retains originals, and verifies before-and-after VRM version, humanoid mapping, expressions, look-at mode, spring-bone definitions, and licensing metadata. The optimized output must also load successfully through the production `AssetRepository` tests. Texture resizing and compression are preferred over mesh reduction because geometry is already modest.

## Build and packaging

- Node `20.19+` or `22.12+` remains a build prerequisite for Character development.
- `npm ci` is an explicit repository setup and CI step. Xcode never downloads dependencies implicitly.
- An Xcode build phase runs `npm run build` only when package, TypeScript, CSS, HTML, model, or motion inputs change.
- The Vite output is generated under DerivedData and copied into the application resources.
- The app bundle contains the runtime HTML, CSS, JavaScript, selected distribution assets, and no Node executable, Vite server, source maps in Release, or `node_modules`.
- Generated `dist` output is not committed and model files are not duplicated in the repository.
- A missing dependency install or failed web build fails the app build with a direct setup instruction; the build never packages stale generated output.

The current single JavaScript chunk is acceptable because Three.js and VRM are required at startup. Code splitting is introduced only if measurement shows lower startup cost or memory; it is not added solely to silence the Vite size warning.

## WebKit security boundary

- Load only the bundled Character directory with narrowly scoped local read access.
- Use a nonpersistent `WKWebsiteDataStore`.
- Apply a content-security policy permitting bundled scripts, styles, blobs required by the loader, and bundled resource fetches while denying external connections.
- Reject navigation outside the bundled runtime root.
- Disable Web Inspector in Release and enable it only in Debug.
- Do not expose raw prompts, response text, tool details, filesystem paths, approval context, credentials, or environment variables to JavaScript.
- Do not expose command execution, URL opening, approval decisions, or arbitrary native method dispatch to JavaScript.
- Validate all callbacks and cap diagnostic message length before presenting them.

Speech previews remain native, so chatty content does not cross the WebKit bridge.

## Failure behavior

Renderer failures never disconnect Codex or close the native controls.

- Before JavaScript is ready, show a lightweight native fallback character and current status.
- If initial model loading fails, retain the fallback and expose the bounded error through the native panel.
- If an avatar switch fails, keep the previous avatar and return it to its current base intent.
- If the WebKit content process terminates, attempt one controlled reload.
- Repeated failure does not create a reload loop; the fallback remains and the user can retry from the context menu.
- A bridge version mismatch is nonrecoverable for that bundled runtime and immediately selects the native fallback.
- WebGL context loss pauses behavior commands until restoration or controlled reload.
- Teardown is idempotent across the coordinator, bridge, WebView, animation controller, asset repository, and window controller.

## Accessibility

- The native overlay exposes the current character status and speech as accessibility labels and announcements.
- The attached panel remains the keyboard-accessible path for all Codex actions.
- Reduce Motion disables dances and large reactions, reduces gaze and head travel, shortens movement transitions, and limits frame rate while preserving state communication.
- Speech bubbles respect Dynamic Type-equivalent macOS text sizing where available and use native contrast/material behavior.
- The context menu exposes quiet mode and response-preview privacy without requiring pointer gestures.

## Testing strategy

### TypeScript unit tests

- Existing asset caching, superseded avatar loads, crossfades, reaction replacement, one-shot return, and disposal tests remain.
- Add base-intent priority and transient-reaction arbitration tests.
- Add deterministic blink tests using an injected clock and random source.
- Add gaze damping, angular limit, disengagement, and non-finite target tests.
- Add expression ownership and viseme-decay tests.
- Add visibility pause/resume and clock-reset tests.
- Add bridge protocol version, validation, readiness, latest-state retention, and disposal tests.

### Swift unit tests

- Snapshot-to-intent mappings for every health and turn state.
- Snapshot diff detection for streaming response, new and completed tool activity, request appearance and resolution, completion, interruption, and task replacement.
- Bubble priority, coalescing, clause detection, dwell time, deduplication, and quiet mode.
- Drag versus click versus pet gesture recognition.
- Panel attachment, screen clamping, display removal, position persistence, and controls visibility migration.
- Bridge serialization, latest-state retention, readiness, version mismatch, malformed callback, and reload limit.
- Native fallback selection and renderer-error containment.

### Contract and integration tests

- Store protocol-v1 valid and invalid JSON fixtures once and consume them from both Vitest and Swift tests.
- Load the real bundled runtime in a test-host `WKWebView` and require a version-1 `ready` handshake.
- Verify both avatars load, intents apply, visibility pauses and resumes, and failed switches retain the previous avatar.
- Simulate content-process failure and verify exactly one reload followed by native fallback.
- Verify external navigation and runtime network requests are denied.

### Manual and profiling matrix

- Both avatars and every motion.
- Rapid state changes and avatar switching.
- Multiple displays, display removal, Spaces, and full-screen applications.
- Sleep and wake, screen lock, and WebKit process termination.
- Reduce Motion and keyboard-only operation.
- Long responses, rapid tool events, simultaneous approval and input requests, interruption, and errors.
- Instruments CPU, GPU, allocations, leaks, and combined app/WebContent memory.
- Three.js renderer counts before and after twenty avatar switches.

## Delivery increments

### Increment 1: Persistent shell and bundled renderer

- Create the character panel and attached controls panel.
- Bundle and load the production Character runtime.
- Add the versioned bridge handshake and native fallback.
- Preserve current Codex functionality unchanged.

### Increment 2: Semantic behavior and procedural life

- Add immutable source snapshots, the pure behavior reducer, and bridge diffs.
- Add base intents, reactions, gaze, blink, emotion, speaking cadence, and visibility lifecycle.
- Keep speech limited to current status during this increment.

### Increment 3: Chatty native speech and direct interaction

- Add bubble policy, streaming previews, activity speech, actionable speech, quiet mode, context menu, click, drag, and pet gestures.
- Keep all approvals in the full native panel.

### Increment 4: Optimization and release hardening

- Produce validated distribution assets below the payload gate.
- Profile and tune frame scheduling and resource lifecycle.
- Complete accessibility, multi-display, failure-recovery, and long-duration tests.

Each increment must pass the full Swift suite and `npm run check` before it is committed. Integration and performance gates are required before the final increment is considered complete.

## Acceptance criteria

- Launch displays the selected living character without starting a local server.
- The character remains responsive and animated while the accessory app is not key.
- Clicking toggles the attached Codex panel; dragging never accidentally toggles it.
- All current Codex tasks, turns, steering, approvals, input requests, errors, and persistence continue working.
- Every documented Codex condition maps to a stable visual behavior and appropriate native speech.
- Streaming and rapid tools remain readable without flicker or an unbounded queue.
- Approval decisions cannot be issued from web content or speech bubbles.
- Character or WebKit failure leaves Codex fully usable through the native panel and fallback.
- Restored and attached panels remain on-screen after display changes.
- Reduce Motion preserves communication while suppressing unnecessary motion.
- Release performance, resource lifecycle, payload, and navigation-security gates pass.
