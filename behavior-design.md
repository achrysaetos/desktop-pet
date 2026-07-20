# Bounded-Continuity Companion Design

## Summary

Desktop Pet is implemented as a quiet companion: continuously present, selectively
attentive, causally expressive, and restrained enough to remain comfortable in
peripheral vision.

The implementation uses deterministic semantic reflexes plus the smallest
internal continuity required for the character's recent behavior to affect its
future rhythm. It does not simulate emotion or reinterpret application events.
The impression of life comes from six observable properties:

1. Continuity through a subtle idle, blinking, and smooth speech physiology.
2. Attention that notices meaningful targets and habituates to repeated input.
3. Causality between application events and visible reactions.
4. Inertia that lets an ordinary committed gesture finish.
5. Constraint that makes quiet presence the normal state.
6. Bounded continuity that prevents autonomous motion from behaving like a
   memoryless timer.

The implementation keeps the existing native semantic bridge, one behavioral
authority, and one full-body VRMA playback owner. It uses one deterministic
motion per semantic role, a seven-motion primary vocabulary, no enabled dances,
and a small quiet/notice/requesting/perform/settle lifecycle. One transient
`restlessness` value tracks quiet bodily continuity against a
per-cycle randomized threshold. It excludes persisted personality values,
weighted candidate selection, simulated emotional drives, contextual idle
selection, motion-family variants, and response-text classification.

## First-Principles Decision

For this product, the perceptual leverage order is:

```text
attention > timing > transitions > restraint > motion variety > emotion
```

A correct quiet reaction is more believable than a varied but questionable
reaction. Incorrect expressiveness is worse than no expressiveness. The design
therefore optimizes for readable causes and temporal coherence rather than
catalog size or behavioral range.

Three approaches were considered:

1. A pure stateless reflex system is simplest, but repeated use would expose it
   as an animated status indicator.
2. A utility system with energy, mood, engagement, and competing drives offers
   more variety, but makes causal behavior harder to explain, test, and tune.
3. A bounded-continuity reflex system preserves fixed semantic meaning while
   allowing recent visible activity to influence quiet-time timing.

The third approach is selected. Internal state may change when the character
moves, but it must never change what an external event means.

## Historical Baseline Before This Implementation

Before this change, the runtime already provided the mechanical foundation:

- `CharacterStateAdapter` produces privacy-safe snapshots and sequenced semantic
  events.
- `CharacterCommandQueue` coalesces snapshots and pointer observations and keeps
  at most one pending event.
- `CharacterWebViewHost` provides strict local bridge decoding, bounded recovery,
  and a native fallback.
- `BehaviorDirector` owns persistent state mapping and semantic reactions.
- `AnimationController` owns avatar generations, mixers, crossfades, one-shot
  completion, return to idle, and disposal.
- `VrmBehaviorApplicator` owns procedural expressions and VRM look-at.
- `AmbientScheduler` owns blink and speech physiology.
- `AdaptiveFrameLoop` reduces cadence and suspends rendering when appropriate.

The previous perceptual limitations were policy problems:

- One standing idle represents nearly every persistent state.
- Events map directly to nod, head shake, or dance without anticipation or
  settling.
- Pointer gaze continuously follows movement.
- Unattended gaze is random rather than causal.
- Speech mouth weight changes randomly every rendered frame.
- The newly added VRMA library is outside the production catalog and conflicts
  with the current broad Vite public-directory copy.

## Goals

- Make the character feel continuously present without frequent performance.
- Make every conspicuous act attributable to application state, a semantic
  event, direct interaction, or one rare bodily adjustment.
- Let recent visible activity affect later quiet-time timing without changing
  semantic event meaning.
- Make working, streaming, requests, completion, and failure visually distinct.
- Prevent cursor chasing, reaction storms, stale actions, and autonomous motion
  while work is active.
- Preserve one owner for full-body playback and one owner for each procedural
  layer.
- Keep all state constant-space, all internal deadlines monotonic, all
  randomness injectable, and all behavior deterministic in tests.
- Preserve privacy, reduced-motion behavior, native UI priority, renderer
  recovery, and exact production packaging.
- Keep the complete behavior policy understandable as one unit while injecting
  only narrow tuning slices into each runtime component.

## Non-goals

- Response sentiment, semantic classification, or assistant-authored animation
  instructions.
- Energy, engagement, valence, mood, curiosity, learned personality, or
  competing-drive simulation.
- Persisted behavioral history, personality values, or cross-session behavioral
  memory.
- Weighted candidate selection, a global utility scorer, behavior tree, planner,
  or general animation engine.
- Multiple variants for one semantic role in the MVP.
- Contextual full-body idles or a full-body talking motion.
- Additive or bone-masked animation, motion matching, custom IK, contact solving,
  or foot locking.
- Separate eye and head procedural systems.
- Lazy optional-motion loading or runtime retry within a semantic family.
- Runtime downloads, third-party animation middleware, or asset-specific
  controller corrections.

## Behavioral Laws

1. Quiet presence is the default result when no semantic behavior is required.
2. Only one component selects behavior and only one component controls full-body
   playback.
3. Attention changes before a deliberate gesture unless critical state requires
   immediate interruption.
4. Native application facts and UI state always outrank animation.
5. Semantic events may leave one pending event; autonomous opportunities never
   queue.
6. Ordinary committed gestures finish. The request gesture may be superseded by
   a terminal event after its protected entry; critical lifecycle state,
   context replacement, suspension, avatar replacement, disposal, and
   reduced-motion changes may interrupt semantic gestures immediately.
7. Pointer attention has a fixed hold and cooldown and cannot be refreshed by
   continuous movement.
8. Working and streaming never autonomously celebrate, dance, or adjust posture.
9. Dances are unavailable: both legacy dances are quarantined, the Dancing
   control is hidden, and the reserved protocol field is always `false`.
10. Reduced motion preserves semantic gaze and expression while suppressing
    semantic and autonomous full-body gestures.
11. Internal continuity may change timing and autonomous eligibility, never the
    meaning, priority, or motion mapping of a semantic event.
12. A semantic event is performed only while it is fresh, belongs to the current
    context epoch, and remains compatible with the latest snapshot.

## Architecture

```text
PetPresentationState + preferences
                |
                v
       CharacterStateAdapter
 snapshot / event / pointer observation
                |
                v
         BehaviorDirector
 fixed semantic reflexes + bounded continuity
       |                    |
       v                    v
 attention target      one active act
       |                    |
       v                    v
 VrmBehaviorApplicator  AnimationController
                            |
                            v
             AssetRepository + motion manifest
```

`BehaviorDirector` is the only mutable behavioral coordinator. Semantic mapping,
freshness, coalescing, continuity updates, and eligibility rules are pure
functions beneath it, not additional stateful services. `AnimationController`
continues to own playback mechanics; it never chooses behavior.

### Implementation boundaries

Native responsibilities remain in the existing Swift character pipeline:

- `DesktopPet/Session/PetSession.swift` and
  `DesktopPet/Session/PetPresentationState.swift` expose application facts only;
  they do not choose motions.
- `DesktopPet/Character/CharacterStateAdapter.swift` owns `contextEpoch`, event
  occurrence time, event sequencing, removal of duration-based celebration, and
  translation from presentation facts to protocol events. Its current terminal
  and request de-duplication sets are replaced by constant-space latest/bounded
  state; the design does not carry unbounded per-task histories forward.
- `DesktopPet/Character/CharacterProtocol.swift` defines the exact version-3
  snapshot, event, and pointer DTOs.
- `DesktopPet/Character/CharacterCoordinator.swift` supplies persisted
  preferences, the actual panel attention target, and direct-interaction state.
  It publishes the reserved `dancing` field as `false`. The panel owner reports
  its final frame after `CharacterPlacement.conversationPlacement`; the
  coordinator does not infer it from stale window state. No behavioral timing
  preference is added.
- `DesktopPet/Character/CharacterCommandQueue.swift` keeps snapshot and pointer
  coalescing, latches `directInteraction == true` until delivery, and retains at
  most one pending event. It may drop an already-stale event, but renderer policy
  remains the final freshness authority.
- `DesktopPet/Character/CharacterWebViewHost.swift` transports exact commands,
  recovery state, and readiness only. It contains no behavior policy.

Renderer responsibilities remain separated by the existing TypeScript modules:

- `Character/src/protocol.ts` performs exact version-3 validation and no policy.
- `Character/src/productionCharacterRuntime.ts` orders snapshot, event, pointer,
  render-policy, and frame-loop application without choosing reactions.
- `Character/src/behaviorDirector.ts` is the sole owner of fixed semantic
  mapping, event freshness, the act lifecycle, attention resolution, bounded
  continuity, and autonomous eligibility.
- `Character/src/ambientScheduler.ts` owns blink and speech physiology only.
- `Character/src/vrmBehaviorApplicator.ts` interpolates the selected attention
  target and applies procedural expression; it never decides what to notice.
- `Character/src/animationController.ts` owns loading, crossfades, completion,
  return to idle, generation safety, and disposal; it reports generation-scoped
  `started`, `finished`, and exactly-once `cancelled` lifecycle events.
- `Character/src/assetRepository.ts` loads only IDs supplied by the generated
  catalog and owns no release or behavior policy.

The asset compiler reads the one tracked manifest and generates the separated
catalog types and release views:

- `Character/src/motionCatalogTypes.generated.ts`
- `Character/src/productionMotionCatalog.generated.ts`
- `Character/src/developmentMotionCatalog.generated.ts`
- `Character/src/quarantinedMotionCatalog.generated.ts`
- `Character/production-motion-assets.txt`
- `Character/XcodeCharacterInputs.xcfilelist`
- `Character/XcodeCharacterOutputs.xcfilelist`

`Character/src/catalog.ts` exposes the appropriate generated definitions to each
runtime. The Xcode lists combine the manifest-derived production motions with the
fixed runtime artifacts and avatar files. Generated outputs are committed and
verified for freshness; no second handwritten motion inventory is permitted.

`CharacterCelebrationState`, persisted `lastCelebrationTime`, persisted
`nextDance`, and their migration paths are removed. They existed only to support
the duration-based automatic dance policy rejected by this design. No transient
dance selection state remains in `BehaviorDirector`.

Legacy celebration keys are ignored by backward-compatible preference decoding,
and the next successful save writes only the current preference schema. This
design adds no behavioral preference or behavioral migration.

## Native Semantic Boundary

Native code remains authoritative for:

- Application mode and render policy.
- Streaming and active-tool state.
- Approval, input, and attention requirements.
- Completion, failure, interruption, and explicit exceptional-success events. A
  turn's elapsed duration alone is not an exceptional-success signal.
- Avatar, scale, actual panel attention target, and reduced-motion preferences.
  `dancing` remains a reserved snapshot field and native always sends `false`.
- Pointer position and whether an observation accompanies direct interaction.

No prompt, response, path, command, tool argument, approval content, credential,
raw error, task ID, or protocol traffic enters the renderer.

### Protocol version 3

The native and renderer bridge now validates exact version-3 object keys. The
Swift producer, command queue, JavaScript decoder, readiness handshake, recovery
replay, fixtures, and tests changed atomically so no mixed version-2/version-3
runtime was committed.

Every version-3 event retains the existing importance and sequence semantics and
has these exact common fields in addition to any kind-specific payload:

```text
protocolVersion: 3
sequence
contextEpoch
occurredAtMilliseconds
importance
kind
```

`sequence`, `contextEpoch`, and `occurredAtMilliseconds` use the existing
canonical unsigned-decimal-string representation so JavaScript never loses
integer precision. `sequence` is the event revision; it is not renamed merely to
introduce version 3. The occurrence timestamp is native wall-clock time used only
to reject an event delayed before renderer delivery. Renderer lifecycle
deadlines continue to use its injected monotonic clock. Invalid or implausibly
future timestamps are rejected at the bridge boundary.

The version-3 event union is:

```text
requestArrived
turnCompleted { completion: external | standard }
turnFailed
turnInterrupted
exceptionalSuccess
```

`exceptionalSuccess` requires a real explicit native source. None exists in the
current app-server event stream, so it remains dormant until such a source is
introduced; the state adapter must not synthesize it from duration. Version 2's
automatic celebration completion variants and unused `explicitCelebration`
event are removed.

The `dancing` snapshot field remains reserved for protocol compatibility, but
native always publishes `false`, the renderer treats it as playback-inert, and
the settings UI exposes no Dancing toggle. A future dance feature requires
corrected assets and a coordinated protocol/behavior change; this implementation
does not treat the dormant field as authorization to play a dance.

### Context replacement

The version-3 snapshot gains one exact key and corrects one existing key:

```text
contextEpoch: canonical unsigned decimal string
panelTarget: { x, y } | null
```

`panelTarget` uses the same finite normalized `[0, 1]` coordinate space and
top-origin convention as pointer attention. Native projects the ray from the
character-frame center toward the actual final panel-frame center onto the
character bounds, then normalizes that boundary point. This preserves both the
real above/below placement and any horizontal displacement caused by screen-edge
clamping. It replaces the unused version-2 `panelSide: left | right | null`,
which does not match the native placement algorithm.

Native code increments `contextEpoch` whenever the selected task context changes.
It does not encode or hash task identity. A new epoch clears the active act, the
pending event, semantic settle state, pointer attention, and working-duration
state. Context replacement preserves transient bodily restlessness
because it describes the character's recent visible activity, not the task.
Rapid task switching therefore cannot manufacture an autonomous adjustment.

Renderer recovery replays the current epoch and snapshot. It does not invent a
new epoch.

### Pointer observation

The pointer command becomes either `null` or one exact observation:

```text
{
  x
  y
  directInteraction
}
```

An entry observation or direct interaction may request pointer attention.
Ordinary movement only updates the current coordinate; it never renews the
attention hold.
A pending `true` value survives pointer coalescing until delivered, so a press
cannot be erased by a later move. Delivery consumes the latched value; a later
ordinary move carries `false`. Pointer observations remain best-effort and
nonsemantic.

`directInteraction` is wired from the native interaction state into the pointer
command; changing native render policy alone would be insufficient. Panel gaze
is disabled while `panelTarget` is `null`. Native reports the direction derived
after actual panel layout instead of inventing a renderer-side direction.

## Behavior State

`BehaviorDirector` owns only:

- The latest snapshot and `contextEpoch`.
- One active act.
- At most one pending semantic event.
- The current resolved attention target.
- One pointer-attention hold deadline, one exit-grace deadline, and one pointer
  cooldown deadline.
- The time continuous non-streaming work began and whether its thinking gesture
  has played.
- One bounded transient `restlessness` value in `[0, 1]` and its sampled
  quiet-time threshold.

All runtime deadlines use one injected monotonic clock. No task IDs, response
content, unbounded history, candidate scores, emotional values, or behavioral
event history are stored.

Decision precedence is:

1. Critical lifecycle state, context replacement, or reduced-motion change.
2. Fresh semantic event.
3. Eligible pointer attention.
4. Eligible autonomous adjustment.
5. Quiet presence and physiology.

The first eligible category wins. No cross-category score is calculated.

### Event freshness and coalescing

At runtime ingress, wall-clock validation rejects events that are from the
future or already older than their maximum age. The remaining freshness is
converted once into a monotonic expiry so later clock changes cannot revive or
prematurely expire an event:

| Event | Maximum age |
| --- | ---: |
| Request arrival | 1,500 ms |
| Completion | 4,000 ms |
| Failure | 4,000 ms |
| Interruption | 4,000 ms |
| Explicit exceptional success | 4,000 ms |

Immediately before `notice` begins, the director revalidates monotonic expiry,
`contextEpoch`, the latest snapshot, suspension state, and pending-slot
compatibility. The newest event of the same semantic kind replaces the older
one. Failure supersedes completion and request arrival. Completion supersedes
request arrival.
Interruption clears a pending request reaction and settles without queueing a
failure gesture. If no pending slot is available, a lower-priority event is
dropped rather than accumulated.

Autonomous opportunities never queue. A stale or incompatible pending semantic
event is discarded silently and the latest persistent presentation wins.

## Act Lifecycle

A deliberate full-body act contains:

```text
cause
motion
generation
noticeUntil
protectedUntil
settleUntil
```

Its lifecycle is:

1. `notice`: resolve semantic gaze and optional expression for 160 ms.
2. `requesting`: submit the generation-scoped one-shot and wait for its
   `started` lifecycle event without pretending rejected playback began.
3. `perform`: hold the committed act while the one-shot plays.
4. `settle`: begin when playback reports `finished` or `cancelled`, retain
   semantic gaze and expression for 800 ms, then return to
   persistent presentation. A normal completion may use a 1,200 ms settle for a
   slightly calmer release; it does not select a different motion.

Playback rejection or pre-start cancellation is generation-fenced and settles
without inventing a start. Native receives `reactionCompleted` only after the
semantic settle ends. Generation checks discard stale callbacks. Critical
lifecycle changes interrupt immediately.
An autonomous `Weight Shift` is interruptible by any semantic act.
`Hand Raising` has a 350 ms protected entry window; after that, a completion,
failure, or interruption may supersede it so a fast task does not produce a
delayed reaction sequence. Other ordinary committed semantic gestures finish.

No dance act exists in the shipped director. Both legacy dances are quarantined,
and the five newer dances are audition-only, so none can enter this lifecycle.

## Persistent and Semantic Behavior

### Ready

- Play the primary breathing idle with neutral expression and forward attention.
- Increase `restlessness` only while the renderer is visible, the mode is ready,
  no act is active, pointer attention is inactive, and reduced motion is off.
- At the start of each quiet cycle, uniformly sample one threshold from 240 to
  360 seconds using the injected random source. Keep that threshold fixed for
  the cycle so frame cadence cannot affect the result.
- Accumulate `eligibleQuietDelta / sampledThreshold` and clamp restlessness to
  `1.0`. At `1.0`, play `Weight Shift` only if quiet eligibility still holds.
- When the controller reports that any deliberate full-body motion
  actually started, including `Thinking`, subtract `0.6` from restlessness and
  clamp at zero.
- A started `Weight Shift` resets restlessness to zero and samples the next
  cycle's threshold.
- Notice phases and rejected or cancelled motion requests do not mutate bodily
  continuity. If an eligible `Weight Shift` request is rejected or cancelled
  before starting, lower restlessness to `0.75`; the opportunity never queues.

Restlessness pauses outside eligible quiet time and is not persisted across app
sessions. Context changes do not reset it because it represents recent bodily
activity rather than task state.

### Working

- Keep the primary idle with focused expression and work-oriented gaze.
- Suppress autonomous behavior.
- After 25 continuous seconds of non-streaming work, play `Thinking` once for
  that working interval if no semantic act is active.
- If any full-body act is active when the threshold is reached,
  skip `Thinking` for that working interval rather than queueing it.
- Leaving working, beginning streaming, or changing context resets the interval.

### Streaming

- Keep the primary idle and work-oriented attention. If the native panel target is
  known and the current work requires the panel, panel attention may replace the
  generic work target.
- Use only the smooth procedural mouth envelope for speech.
- Do not play a full-body talking motion.

### Approval, input, or attention request

- Resolve gaze toward the panel when its side is known, otherwise toward the
  user.
- After the 160 ms notice phase, play `Hand Raising`.
- Settle toward the unresolved request, then let the persistent snapshot continue
  to hold panel/user attention.

### Ordinary completion

- Resolve gaze toward the user.
- Play `Acknowledging`.
- Settle for 1.2 seconds and return to ready presence.

### Explicit exceptional success

- Require an explicit native exceptional-success cause. Elapsed turn duration,
  including the existing 20-second threshold, is not evidence of exceptional
  success and must not qualify the event.
- Resolve gaze toward the user and play `Fist Pump`.
- Never select a dance automatically.

### Failure

- Use a brief subdued expression and user-oriented attention.
- Play `Thoughtful Head Shake`.
- Do not retain sadness or negative state after settling.

### Interruption

- Treat interruption as procedural cancellation, not failure.
- Cancel or supersede an in-flight request reaction after its protected entry
  window, resolve the latest persistent attention target, and settle quietly.
- Do not play `Thoughtful Head Shake` or another full-body gesture.

### Pointer attention

- Direct interaction immediately selects pointer gaze for an 800 ms hold and may
  temporarily outrank a semantic gaze target without interrupting its body act.
- Passive pointer entry may select the same hold only when no semantic target is
  active.
- Pointer exit receives a 350 ms grace period to prevent eye jitter at the
  character boundary.
- Pointer attention then enters a 12-second cooldown.
- Movement during the hold updates the coordinate but cannot extend the hold.
- Movement during cooldown never reacquires attention.
- Pointer attention never triggers a full-body gesture.

## Physiology and Gaze Presentation

`AmbientScheduler` owns only inconspicuous physiology:

- Natural blinking with a bounded 4-to-8-second interval.
- A smooth speaking-mouth envelope.
- One optional blink when semantic attention changes category among neutral,
  user, panel, and work, provided no blink is already active.

While streaming, mouth weight approaches a held target. The target changes every
120 to 250 ms and remains between 0.12 and 0.30. Target sampling uses the injected
random source only at the segment boundary; the current per-rendered-frame random
weight is removed. Attack uses an 80 ms time constant and decay uses a 140 ms
time constant. Ending streaming decays smoothly to zero.

`BehaviorDirector` selects the attention target. `VrmBehaviorApplicator` owns one
rendering interpolation from its current normalized target to the selected target
using a 100 ms exponential time constant. This applies to user, panel, work, and
pointer targets. It does not create a second behavioral attention owner.

Attention resolves independently of full-body playback in this order:

1. Direct pointer interaction.
2. The active semantic act's target.
3. Eligible passive pointer attention.
4. The current streaming or work target.
5. A known native panel target when the persistent snapshot requires attention.
6. Neutral forward attention.

The director emits only attention categories and normalized targets. The
physiology scheduler may receive a one-way category-change signal for the
optional blink; it cannot select or retain attention itself.

Random unattended gaze is removed. `Weight Shift` is the MVP's only autonomous
visible act.

## Motion Vocabulary

The production policy uses exactly seven MVP motions:

| Semantic role | Motion | Playback |
| --- | --- | --- |
| Persistent presence | `Breathing Idle` | Required repeat loop |
| Ordinary acknowledgment | `Acknowledging` | One-shot |
| Attention request | `Hand Raising` | One-shot |
| Long work | `Thinking` | One-shot |
| Failure | `Thoughtful Head Shake` | One-shot |
| Explicit exceptional success | `Fist Pump` | One-shot |
| Autonomous adjustment | `Weight Shift` | One-shot |

`Breathing Idle` is the sole production idle. `Standard Idle` remains
audition-only, and the old `standing_idle` is quarantined, so the release never
combines either one with the primary cohort.

No dance is production-accessible. `Dance A` through `Dance E` are audition-only.
The two formerly shipped dances, `arms_hip_hop_dance` and
`snake_hip_hop_dance`, are quarantined because they do not satisfy the shared
3 cm root-translation gate. Corrected replacements may be reconsidered only as
a later isolated asset change after the same automated and two-avatar manual
gates; this release grants no dance-gate waiver.

`Talking`, `Happy Idle`, `Look Around`, `Clapping`, redundant variants,
emotionally risky motions, premise-dependent motions, and `Idle Transition`
remain outside primary production policy.

## Motion Manifest and Packaging

`Character/motion-manifest.json` is the one versioned canonical asset inventory.
It contains exactly 52 motions: seven `productionPrimary`, zero
`productionExplicit`, 38 `auditionOnly`, and seven `quarantined`. The quarantined
cohort is `Idle Transition`, four obsolete legacy motions, and both legacy
dances. Each motion declares
only physical and release facts:

```text
id
path
role: idle | gesture | dance
loop: repeat | once
availability: productionPrimary | productionExplicit | auditionOnly | quarantined
reducedMotionSafe
```

Behavior mappings, timing, fades, and cooldowns do not live in the manifest.

A development-time manifest compiler:

1. Validates paths, values, roles, loops, and asset structure.
2. Generates the TypeScript motion-ID catalog.
3. Generates a line-oriented production asset allowlist.
4. Generates tracked Xcode input and output file lists.
5. Provides a freshness check that fails when generated derivatives are stale.

Xcode never runs Node.js. Its resource phase consumes the generated tracked lists
and performs filesystem-only staging. Production Vite builds disable broad public
directory copying and copy only the seven current `productionPrimary` assets
(`productionExplicit` is an empty reserved availability). `auditionOnly`,
`quarantined`, `.DS_Store`, source-map, development, and
unrelated public files are absent from production output. Development tooling may
load audition-only assets through a separate explicit audition path; production
runtime code cannot address them.

Manifest validation rejects duplicate IDs or paths, absolute paths, traversal,
URLs, symlinks, unexpected extensions, missing files, invalid role/loop pairs,
and non-boolean reduced-motion declarations.

## Asset Compatibility Gates

Every enabled motion must:

- Parse to exactly one finite, nonempty VRMA animation.
- Construct a finite nonempty clip on both avatars.
- Contain no expression or look-at tracks; those layers remain procedural.
- Begin and end with root translation within 3 cm of the primary idle's root.
- For a repeat loop, end within 5 mm and 2 degrees of its own initial hip root.
- Pass manual review for full-pose loop seam, foot slide, contact, entry and exit
  pose, crossfade quality, framing, expression/gaze compatibility, and semantic
  meaning on both avatars.

A motion requiring an asset-specific controller correction remains disabled.
The chosen primary idle and six selected gestures form one seven-motion
compatibility cohort. This release adds no asset-specific controller correction
and grants no compatibility-gate waiver.

## VRMA Integration

The existing loading shape is retained because it matches the library's intended
pipeline: one `GLTFLoader` registers `VRMLoaderPlugin` and
`VRMAnimationLoaderPlugin`, `AssetRepository` requires exactly one
`VRMAnimation`, and clips are constructed per selected avatar.

Production VRMA contributes humanoid motion only. Expression and look-at remain
procedural owners, so both build-time validation and runtime preflight reject a
production motion with expression or look-at tracks. The playback adapter in
`Character/src/threeVrmPlayback.ts` constructs clips from the library's humanoid
track helper only; it does not add expression tracks or invoke the full helper's
look-at proxy path. This keeps retargeting library-supported without allowing a
future asset to silently compete with `VrmBehaviorApplicator`.

The per-frame order remains:

1. Advance the Three.js animation mixer.
2. Apply procedural expression and the selected look-at target.
3. Update the VRM, including spring bones.

No root-motion stripping, per-file offset, IK correction, hidden animation layer,
or asset-specific fade is added. Every transition uses the same 250 ms fade.
Assets with unacceptable root drift, seam, contact, or framing stay
audition-only or quarantined. This makes asset quality an explicit release
decision rather than accumulating controller exceptions.

The fixed 5:8 production viewport uses one 3% camera safety margin across both
avatars and every motion. This is a presentation envelope, not an asset-specific
correction. Automated integration samples the skinned vertices of all fourteen
avatar/motion combinations and keeps an exact-fit Hand Raising control so the
margin cannot silently disappear.

## Playback

The MVP keeps playback intentionally eager and strict:

- Readiness waits for the selected avatar and all seven production-primary
  motions.
- All production animations are loaded and clips are constructed when an avatar
  becomes ready.
- Any production motion load or clip-construction failure triggers the existing
  native renderer fallback.
- All transitions use one 250 ms crossfade.
- Every one-shot returns to the primary idle.
- The controller keeps only its latest request during an active crossfade.
- A one-shot request receives generation-scoped `started`, `finished`, or
  `cancelled` notification. `BehaviorDirector` enters `perform` only after
  `started`; a request rejected during loading, replacement, reduced motion, or
  disposal cannot leave an act waiting for a completion that will never arrive.
  If a queued fade request is superseded, the controller reports `cancelled`.
- One-shots use `LoopOnce` and hold their final pose only until the return-to-idle
  crossfade starts. Mixer `finished` events are accepted only for the current
  action and playback generation.
- Avatar replacement and disposal remain generation-safe and release mixers,
  actions, clips, and VRMs exactly once.

Lazy optional loading may be reconsidered only after the production catalog is
large enough for measured startup or memory cost to justify the additional async
states.

## Reduced Motion

- Hold a normalized static pose while retaining procedural physiology. Every
  current manifest entry has `reducedMotionSafe: false`, so reduced-motion mode
  never plays `Breathing Idle` or another VRMA.
- Preserve bounded blinking, smooth mouth physiology, slow semantic gaze, and
  restrained expressions.
- Suppress semantic full-body gestures, autonomous adjustment, and all dances.
- Enabling reduced motion immediately interrupts an active full-body act and
  settles into persistent presentation.
- Pointer movement cannot create repeated or expansive head movement.

## Central Tuning

All behavioral numbers have one immutable source of truth, but the runtime splits
them into narrow values so no component receives unrelated policy:

```text
BehaviorTuning
  director: DirectorTuning
  attention: AttentionTuning
  physiology: PhysiologyTuning
  playback: PlaybackTuning
```

The director receives only `DirectorTuning`, the gaze applicator only
`AttentionTuning`, the physiology scheduler only `PhysiologyTuning`, and the
animation controller only `PlaybackTuning`. Relevant tests use the same slices.
Production defaults are:

```text
director.noticeMilliseconds: 160
director.defaultSettleMilliseconds: 800
director.completionSettleMilliseconds: 1200
director.requestProtectedMilliseconds: 350
director.longWorkMilliseconds: 25000
director.quietThresholdMinimumMilliseconds: 240000
director.quietThresholdMaximumMilliseconds: 360000
director.requestMaximumAgeMilliseconds: 1500
director.terminalMaximumAgeMilliseconds: 4000

attention.pointerHoldMilliseconds: 800
attention.pointerExitGraceMilliseconds: 350
attention.pointerCooldownMilliseconds: 12000
attention.gazeTimeConstantMilliseconds: 100

physiology.mouthTargetMinimumMilliseconds: 120
physiology.mouthTargetMaximumMilliseconds: 250
physiology.mouthWeightMinimum: 0.12
physiology.mouthWeightMaximum: 0.30
physiology.mouthAttackMilliseconds: 80
physiology.mouthDecayMilliseconds: 140
physiology.blinkMinimumMilliseconds: 4000
physiology.blinkMaximumMilliseconds: 8000

playback.crossfadeMilliseconds: 250
```

Timing changes require explicit test updates. The only stochastic values are
blink interval, mouth target and interval, and the sampled autonomous threshold
duration. Clock and random sources are injected for deterministic tests.

## Failure and Recovery

- Required asset or clip failure uses the existing native fallback.
- An invalid version-3 payload is rejected without partially mutating behavior.
- A context-epoch change clears transient behavior before applying the new
  snapshot.
- Suspension, page hiding, avatar replacement, context loss, and disposal cannot
  resume a stale half-finished act.
- Resume resets physiology and monotonic sampling baselines without advancing
  restlessness for suspended time. It preserves the remaining sampled quiet-time
  threshold.
- A stale controller completion cannot advance a newer act.
- Renderer recovery replays current persistent state but never replays historical
  semantic events.
- Native panel, status menu, retry, click-through, reduced-motion, reset-position,
  and quit controls remain independent of renderer health.

## Testing Strategy

### Manifest and packaging tests

- The manifest and every generated derivative are fresh and internally
  consistent.
- Production and Xcode motion inventories contain exactly the seven
  `productionPrimary` assets; `productionExplicit` is currently empty.
- `auditionOnly`, `quarantined`, `.DS_Store`, source-map, and unrelated
  development files are rejected.
- Asset paths and compatibility gates are enforced.

### Behavior timeline tests

- Priority ordering and notice/requesting/perform/settle timing.
- One active act, one priority-aware pending event, same-kind coalescing, and
  terminal-event supersession.
- Maximum event ages, timestamp validation, epoch checks, and latest-snapshot
  revalidation immediately before notice.
- Critical lifecycle interruption and generation-safe stale completion handling.
- Request-reaction protected entry and terminal-event preemption.
- Ready-only restlessness accumulation, pause behavior, act-driven reduction,
  fixed per-cycle threshold, rejection backoff, and Weight Shift reset.
- Threshold samples stay within 240 to 360 seconds and frame cadence does not
  affect accumulated restlessness.
- One thinking gesture per continuous non-streaming work interval.
- Streaming uses no full-body talking motion.
- Pointer hold, exit grace, cooldown, non-refresh, latched direct interaction,
  and semantic-target precedence.
- A null panel target disables panel gaze; a real final panel frame produces the
  expected normalized direction, including clamped horizontal displacement.
- Context replacement with otherwise identical snapshot content.
- Reduced-motion interruption and full-body suppression.
- Suspension, resume, avatar replacement, recovery, and disposal.
- Fixed clock and random inputs produce identical results.

### Playback tests

- Eager loading and clip construction for the exact production inventory.
- One uniform crossfade duration and return to primary idle.
- Latest-request behavior during a crossfade.
- Started/finished/cancelled request outcomes, including a queued request that is
  superseded before playback.
- One-shot completion, stale mixer events, avatar supersession, and disposal.
- Required-asset failure reaches native fallback without partial playback.

### Manual evaluation

Run one representative desktop session on each avatar. Each session includes
ready time, long work, streaming, an approval or input request,
ordinary completion, separate failure and interruption cases, pointer activity,
reduced motion, suspension, and resume. The dormant `exceptionalSuccess` path is
covered by deterministic renderer tests until a genuine native source exists.

Review whether:

- Every conspicuous action has an understandable cause.
- The character is quiet enough for peripheral use.
- Gaze changes feel attentive rather than snappy or cursor-driven.
- Gestures enter, finish, and settle without visible pose discontinuity.
- Repetition is acceptable with one motion per semantic role.
- Reduced motion remains semantically clear and comfortable.

If repetition is not visibly problematic, variants remain deferred.

## Acceptance Criteria

The bounded-continuity MVP is complete when:

1. Exactly one manifest controls motion runtime IDs and the motion entries in
   generated production/Xcode inventories.
2. Production copying is allowlisted and the production verification gate passes.
3. The seven-motion cohort passes automated validation and two-avatar audition.
4. Protocol version 3 is coordinated across native production, command queuing,
   exact renderer decoding, readiness, recovery, fixtures, and tests.
5. `contextEpoch` clears stale task behavior without exposing task identity.
6. Event age, coalescing, and latest-state checks prevent delayed reactions.
7. Every deliberate gesture follows notice, requesting, perform, and settle.
8. Interruption never maps to failure and elapsed duration never maps to
   exceptional success.
9. Pointer movement cannot indefinitely refresh attention and direct interaction
   survives command coalescing until delivery.
10. Ready time is the only source of autonomous full-body motion.
11. Restlessness affects autonomous quiet timing only; semantic mappings remain
    fixed under every restlessness value and sampled threshold.
12. Streaming uses stable idle, attention, and smooth mouth physiology only.
13. Ordinary completion cannot celebrate or dance. Explicit exceptional success
    can select only `Fist Pump`; all dances remain unavailable to production.
14. Reduced motion selects no semantic or autonomous full-body gesture and has a
    safe static fallback.
15. Suspension and recovery cannot resume historical acts or events.
16. No private task or response content enters renderer state or diagnostics.
17. Renderer tests, Swift bridge tests, typechecking, production verification,
    embedded verification, asset gates, and both manual sessions pass.

## Deferred Growth Path

Enhancements are considered only in this order and only after observed need:

1. Tune timing and gaze presentation.
2. Add one motion variant where real sessions show distracting repetition.
3. Add one contextual idle if expression/gaze settling is insufficient.
4. Add separate eye-leading and head-following attention.
5. Reconsider response affect only if a specific emotional distinction remains
   missing after the preceding improvements.

Each enhancement requires its own design review. No response-affect design is
active as part of this MVP or its implementation plan.
