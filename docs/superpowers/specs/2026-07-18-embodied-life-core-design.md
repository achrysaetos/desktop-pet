# Embodied Life Core Design

**Status:** Approved

**Date:** 2026-07-18

## Summary

Desktop Pet will evolve its six-motion proof of concept into a restrained, stateful behavior system that can use the full bundled VRMA library coherently. The character will appear to notice selectively, act for a reason, settle into the result of that action, and remain comfortably quiet between meaningful moments.

The design deliberately avoids a general animation planner, biomechanics engine, or personality simulation. It retains the existing native semantic boundary, generation-safe animation controller, procedural VRM behavior, and adaptive frame loop. A compact `BehaviorDirector` becomes the single behavioral authority, supported by a small life-state reducer, an attention controller, typed behavior definitions, and one shared physical motion manifest.

The governing principle is:

> Every conspicuous action must have a readable cause, and every action must change what is likely to happen next.

## Current Baseline

The current implementation already has strong boundaries:

- `CharacterStateAdapter` publishes privacy-safe application modes and sequenced semantic events.
- `CharacterRuntime` validates bridge input and coordinates playback, behavior, ambient physiology, and frame scheduling.
- `BehaviorDirector` owns persistent presentation and one active plus one pending reaction.
- `AnimationController` owns avatar replacement, mixers, actions, crossfades, generation cancellation, and disposal.
- `VrmBehaviorApplicator` owns procedural look-at and expressions.
- `AdaptiveFrameLoop` reduces rendering cadence while idle and suspends work when requested.
- Production WebKit uses a nonpersistent data store, a strict content security policy, local assets, exact protocol decoding, and a native fallback.

The proof of concept is intentionally narrow:

- `catalog.ts` lists two avatars and six motions.
- Persistent behavior returns to one standing idle.
- Semantic events map directly to nod, head shake, or one of two dances.
- Pointer gaze follows continuously whenever ambient gaze is permitted.
- `AmbientScheduler` independently produces random gaze opportunities.
- `AssetRepository` loads every catalog motion through one all-or-nothing `Promise.all`.
- `AnimationController` constructs every catalog clip and action for each loaded avatar and uses one fixed 250 millisecond fade.

The newly added library contains 46 additional VRMA files: 41 ordinary motions and five dances, bringing the bundled total to 52. Most ordinary motions are spatially in place and return close to their initial pose. The new dances have substantial rotational loop seams and must not hard-loop. `Idle Transition` has material hip displacement and requires transition-only audition. No new motion carries expression or look-at animation, so procedural facial and attention layers remain compatible.

There is also an immediate build integration failure. Vite copies all of `public`, while production verification and Xcode resource staging allowlist only the original models and six motions. The shared asset manifest and controlled copying described below must be implemented before behavior expansion.

## Goals

- Use the complete validated VRMA vocabulary through coherent, contextual behavior.
- Create perceived agency through attention, causality, commitment, recovery, and restraint.
- Support an adaptive companion with a light, content-free persistent temperament.
- Preserve one clear full-body animation authority while layering gaze, expression, blink, and speech behavior.
- Make ordinary success, failure, waiting, work, attention requests, interaction, and idle time feel temporally connected.
- Keep the implementation small enough to understand, test, and tune as a whole.
- Isolate malformed or missing optional assets so they cannot prevent renderer startup.
- Preserve privacy, strict protocol validation, reduced-motion behavior, bounded memory, and deterministic testing.
- Keep production packaging, runtime lookup, validation, tests, and audition tooling on one asset inventory.

## Non-goals

- A general-purpose planner or behavior-tree framework.
- Separate perception, belief, appraisal, intention, performance, motor, and memory services.
- Center-of-mass analysis, support-foot graphs, contact IK, inertialization, or runtime foot locking.
- Additive emotional body poses over arbitrary full-body VRMA clips.
- Procedural eye-head-torso IK beyond the VRM look-at system.
- Desktop-window acceleration, drag inertia, or balance-recovery physics.
- Props for phone, music, food, or other premise-dependent actions.
- Persisted emotions, event logs, prompts, files, tool details, or user-activity history.
- Familiarity progression, attachment mechanics, implicit preference learning, or online reinforcement learning.
- An LLM in frame-to-frame behavior selection.
- Runtime asset downloads or third-party animation plugins.

## Behavioral Laws

The implementation must preserve these invariants:

1. A visible action is caused by a semantic event, direct interaction, an internal drive, or recovery from a previous act. A clock deadline only creates an opportunity to reconsider.
2. Deliberate full-body action is preceded by a short attention or expression change unless immediate interruption is required for safety or clarity.
3. Only one component controls full-body motion. Procedural layers cannot start competing body animation.
4. Actions update internal state, motion debt, and recent-family memory before another act is selected.
5. Quiet presence is always eligible and normally occupies most visible runtime.
6. Critical application state remains visible immediately. Animation never delays native UI or functional state publication.
7. Repeated stimuli habituate. Repeated motions become less likely until their declared family cooldown expires.
8. High-intensity behavior requires a proportionate cause and sufficient energy.
9. Reduced motion favors stable idles, restrained expression, slow semantic gaze, and small acknowledgments.
10. No behavior implies emotional dependency, neglect, suffering from absence, or access to private task content.

## Architectural Decision

Use one compact embodied behavior core around the existing playback boundary.

```text
Native semantic snapshot/events + persisted temperament
                         |
                         v
                  BehaviorDirector
       context + life state + recency + motion debt
              |                         |
              v                         v
      AttentionController       Behavior definition
       gaze / expression      notice -> perform -> settle
              |                         |
              v                         v
      VrmBehaviorApplicator     AnimationController
                                         |
                                         v
                          AssetRepository + motion manifest
```

The design rejects two alternatives:

- A weighted random animation pool is small but cannot provide causal continuity, proportionality, or reliable quietness. More assets would make its repetition and contradiction more visible.
- The full Embodied Life Engine architecture is expressive but introduces too many state owners and tuning seams for the current product. Most of its perceived-life benefit can be produced by attention, a four-value state model, three-stage behavior acts, contextual idles, and restraint.

## Component Responsibilities

### `BehaviorDirector`

`BehaviorDirector` remains the single behavioral authority. It owns:

- The latest semantic snapshot.
- Pending semantic events and their expiration.
- The current behavior act and commitment phase.
- The four-value session life state.
- Recent motion-family history and family cooldowns.
- One bounded `0...1` motion-debt value.
- Seeded candidate selection.
- The next ambient reconsideration opportunity.
- A bounded, development-only decision trace.

It does not own Three.js objects, parsed VRMA data, native persistence, or low-level expression implementation.

The director updates continuous state from a monotonic clock but runs arbitration only when something could reasonably change the decision:

- A valid semantic event arrives.
- The semantic snapshot changes meaningfully.
- A pointer interaction becomes salient.
- The current behavior finishes or is interrupted.
- An ambient reconsideration deadline arrives.

An ambient deadline never directly starts motion. It causes candidate scoring, in which quiet presence may win.

### `LifeState`

`LifeState` is a pure, bounded reducer with four session values:

| Value | Range | Function |
| --- | --- | --- |
| `energy` | 0...1 | Eligibility and intensity of vigorous action |
| `restlessness` | 0...1 | Causal pressure for shifting, stretching, surveying, or boredom |
| `engagement` | 0...1 | Attention toward the task or user rather than the environment |
| `valence` | -1...1 | Short-lived positive or negative aftereffect |

State evolves from elapsed time, semantic context, interaction, and completed behavior effects:

- Quiet presence slowly restores energy and allows restlessness to rise.
- Conspicuous motion consumes energy and lowers restlessness.
- Working, streaming, approval, and input modes raise engagement toward mode-specific targets.
- Success adds positive valence; failure or interruption adds negative valence; both decay toward neutral.
- Stretching, yawning, recovery, celebration, and social acts declare small explicit state effects.
- Suspension analytically decays transient values on resume without inventing unseen events.

Surprise, arousal, confidence, task investment, and novelty are derived values used during one decision. They are not stored as overlapping state variables.

### `AttentionController`

The attention controller replaces independent random gaze and continuous pointer following. It accepts semantic and renderer-local observations and produces one resolved attention target.

Supported targets are:

- `neutral`: relaxed forward gaze.
- `user`: direct but bounded eye contact.
- `panel`: the known left or right native panel direction.
- `work`: a stable task-oriented direction.
- `pointer`: a normalized local pointer position.
- `ambient`: an occasional low-salience environmental point.

Each observation has salience, minimum dwell, maximum dwell, and habituation. The pointer becomes salient only after direct interaction, entry into the character's personal area, or a sufficiently sharp movement after a quiet period. Small continuous movement does not continually refresh pointer attention.

The notice phase changes attention before full-body playback. Procedural gaze may continue during a compatible full-body motion, but full-body actions can request a stable or released gaze policy. Major target changes may request a blink. No custom torso or contact IK is introduced.

### Physiology

`AmbientScheduler` is narrowed to physiology or renamed accordingly. It continues to provide:

- Bounded natural blinking.
- Restrained speech-mouth pulses while streaming.
- Optional blink coupling requested by attention changes.

It no longer selects unattended gaze. Physiology may be stochastic because it is not conspicuous semantic behavior, but randomness remains clock- and seed-injectable for tests.

### `AnimationController`

`AnimationController` keeps responsibility for:

- One active full-body action.
- Persistent idle playback.
- Loop versus one-shot configuration.
- Per-motion fade policies.
- Generation-safe cancellation and completion.
- Transactional avatar replacement.
- Lazy avatar-specific clip and action creation.
- Complete mixer and avatar disposal.

The controller does not select behavior. It reports whether a requested motion started, became unavailable, completed, or was superseded. Critical behavior may crossfade out of any current motion immediately. Normal semantic behavior waits for a noninterruptible perform phase. Ambient behavior may be abandoned rather than queued.

## Persistent Temperament

Native preferences persist four bounded traits and one seed:

| Trait | Effect |
| --- | --- |
| `vitality` | Baseline energy and preference for energetic variants |
| `curiosity` | Ambient attention and exploratory-action preference |
| `sociability` | User-directed gaze and social acknowledgment preference |
| `expressiveness` | Reaction intensity and willingness to spend motion debt |

Initial trait values remain inside `0.35...0.65`, a deliberately narrow range around a balanced default. They bias scores and rates but never override semantic priority, reduced motion, cooldowns, interruption rules, or explicit settings.

The native layer generates and saves the values once. `CharacterPreferences` must migrate existing version-one data without losing position, avatar, scale, click-through, reduced-motion, or celebration state. The character protocol advances from version 2 to version 3 and includes temperament in the replaceable snapshot. No browser persistence is used.

Transient emotion, state values, detailed event history, and decision traces are never persisted. Familiarity and learned preference are excluded from this version.

## Behavior Definitions

A behavior act represents meaning rather than one animation. Definitions remain typed TypeScript data, not a general graph language. Each definition declares:

- An identifier and semantic family.
- Valid causes and semantic preconditions.
- Candidate motion IDs.
- State and temperament affinities.
- Notice target and expression.
- Settle target, expression, and idle family.
- Energy and motion-debt costs.
- State effects on successful completion.
- Family cooldown and repetition penalty.
- Interruption policy and maximum age.
- Reduced-motion behavior or substitute.

Initial behavior families are:

- `quietPresence`
- `acknowledge`
- `requestAttention`
- `greet`
- `think`
- `survey`
- `selfAdjust`
- `celebrate`
- `recover`
- `play`
- `speakGesture`

This catalog is intentionally semantic and small. New motion variants normally extend an existing behavior definition rather than adding controller branches.

## Candidate Selection

Hard constraints filter candidates first:

- The cause is still current and has not expired.
- The renderer is visible and animation is not suspended.
- The behavior is compatible with reduced motion.
- At least one motion variant is available, or the behavior has a procedural-only fallback.
- Energy meets the behavior's minimum.
- The semantic mode permits its level of distraction.
- Its family cooldown and commitment rules permit selection.
- Required visual premises are satisfied.

Eligible candidates receive a compact utility score:

```text
cause strength
+ semantic context fit
+ life-state fit
+ temperament fit
+ novelty
- recent-family repetition
- motion debt
- transition cost
```

Critical semantic events always outrank autonomous candidates. Explicit dance commands outrank ordinary behavior unless a critical attention or failure state intervenes. Working and streaming strongly suppress autonomous full-body motion. Quiet presence is always eligible and receives a context-dependent positive score.

The director chooses among the best few candidates with bounded seeded randomness. A candidate far below the best score cannot win merely because of randomness.

Motion debt is the only general distraction budget. It rises according to visible intensity and duration, then decays during stillness. Energy describes the character; motion debt protects the user. Family cooldowns exist only to prevent recognizable repetition and are not a second general budget.

## Behavior Lifecycle

Every full-body behavior uses three phases:

1. **Notice** changes gaze and possibly expression. It is brief, skippable for urgent interruption, and does not block native UI.
2. **Perform** plays one full-body VRMA. Explicit dancing may chain separate dance acts while the native dancing state remains enabled.
3. **Settle** applies state effects and selects a context-sensitive persistent idle, gaze, and expression.

Only the perform phase normally owns full-body motion. Notice and settle rely on procedural behavior and the persistent idle carrier.

Interruption policies are deliberately coarse:

- `immediate`: critical attention, failure, avatar replacement, suspension, and reduced-motion changes may crossfade immediately.
- `afterNotice`: a semantic act may yield before its perform phase begins.
- `finishPerform`: ordinary committed acts finish their one-shot before another noncritical act begins.

The system does not initially require per-frame safe-cut annotations. If visual testing identifies a recurring transition problem that fades cannot solve, the smallest motion-specific rule may be added to the manifest.

## Contextual Continuity

The body carries history through ordinary assets rather than additive bone manipulation.

- Neutral ready state chooses among breathing, standard, and ordinary idle carriers.
- Positive valence favors happy idle briefly after success.
- High restlessness favors weight shift before a self-adjust behavior becomes necessary.
- Negative valence favors quieter breathing or looking-down presentation during recovery.
- High engagement favors attentive or thinking presentation.

Examples:

- A request arrives: gaze reaches the panel first, an acknowledgment or hand raise plays, and the character remains attentively oriented while the snapshot still requests attention.
- A normal completion arrives: the character notices, nods or makes a restrained positive gesture, then retains a short happy-idle afterglow.
- A major eligible completion may clap, cheer, make a victory gesture, or dance according to cause strength, energy, temperament, cooldown, and motion debt.
- A failure produces a bounded negative impulse, then selects head shake, wiping sweat, pouting, or relieved recovery as context permits. It does not remain sad indefinitely.
- During quiet ready time, restlessness grows. At an ambient opportunity the character may still remain quiet, glance around, shift weight, stretch, rub a shoulder, or yawn. The selected act lowers restlessness and raises motion debt, making another visible act less likely.
- Streaming uses restrained mouth behavior continuously and occasional talking gestures. It does not hard-loop conspicuous full-body talking for the entire response.

## Motion Manifest

One versioned JSON manifest is the authoritative physical inventory for runtime loading, production packaging, Xcode staging, verification, tests, and development audition controls.

Each motion declares only metadata used by the initial system:

```text
id
label
path
family
role: idle | gesture | dance
loop: repeat | once
energy
intensity
fadeInMilliseconds
fadeOutMilliseconds
transitionClass: neutral | expansive
rootPolicy: inPlace
cooldownFamily
reducedMotionSafe
preload: bootstrap | lazy
availability: enabled | explicitOnly | quarantined
premise: none | phone | music
```

The JSON data is validated into a branded runtime `MotionId`; behavior definitions are checked against the manifest in tests and during development startup. This keeps one asset inventory without introducing TypeScript code generation or duplicating IDs across build scripts.

Manifest validation rejects:

- Duplicate or malformed IDs.
- Absolute paths, traversal, URLs, unexpected extensions, symlinks, and files outside the bundled public root.
- Missing files.
- Nonfinite numeric metadata or values outside declared bounds.
- Repeat-loop declarations that fail loop-seam thresholds.
- In-place clips with excessive root displacement.
- Bootstrap entries that are quarantined or premise-dependent.

The complete set of 52 motions must appear in the manifest. Inclusion does not mean autonomous eligibility.

## Motion Curation

The production behavior library uses the assets as semantic variants:

- Breathing Idle, Standard Idle, Idle, Happy Idle, and Weight Shift are contextual carriers.
- Thinking, Plotting, Looking, Looking Down, Look Around, Looking Behind, Acknowledging, and the nods support cognition and attention.
- Neck Stretching, Shoulder Rubbing, Yawn, and Bored support autonomous bodily drives.
- Greeting, Quick Formal Bow, Salute, Bashful, Thankful, Hand Raising, and Reacting support social acts.
- Clapping, Cheering, Fist Pump, Excited, Happy, and Victory provide graduated positive response.
- Head shakes, Pouting, Wiping Sweat, and Relieved Sigh provide negative response and recovery.
- The five new dances and two original dances are explicit or exceptional play variants.

The initial curation rules are:

- Semantic duplicates become variants within one behavior family.
- Dances play once. Continued explicit dancing selects another eligible dance after completion or a brief settle; no dance hard-loops.
- `Idle Transition` starts quarantined from autonomous selection because of measured hip displacement and is enabled only after transition-specific visual audition.
- `Texting` and `Listening To Music` start `explicitOnly` because their implied props or premise may be visually incoherent.
- Any clip that fails structural, root, loop, avatar, or subjective visual validation remains in the manifest and audition tool but is marked `quarantined`.
- No one-off controller branch is added to rescue a malformed motion.

## Loading and Playback

Loading uses two tiers:

- `bootstrap` contains at least one safe idle plus essential acknowledgment, attention, and failure recovery. Runtime readiness waits only for required bootstrap assets and the avatar.
- `lazy` contains all other variants and loads on first need or explicit audition.

`AssetRepository` exposes cached per-motion loading rather than an all-or-nothing catalog promise. An optional failure marks only that motion unavailable for the lifetime of the runtime. The director re-scores remaining variants and may fall back to gaze, expression, a safe acknowledgment, or quiet presence.

Parsed VRM animation data is shared across avatar changes. Avatar-specific clips and actions are constructed lazily and retained until that avatar is disposed. The total catalog is bounded, so an eviction policy is unnecessary.

At least one bootstrap idle is required. If every required idle or the selected avatar fails, the existing bounded renderer failure path activates the native fallback. An optional dance, social gesture, or ambient motion can never prevent startup.

Per-motion fade metadata replaces the fixed global fade. The first implementation does not add a general anchor graph, contact solver, or inertialization. Root and seam validation plus contextual idles provide the physical baseline. Dances and expansive gestures crossfade back into a suitable idle rather than snapping or looping.

## Native Semantic Boundary

Native code remains authoritative for facts it already owns:

- Application mode.
- Streaming and active-tool state.
- Approval, input, and attention requirements.
- Completion, interruption, failure, and explicit celebration events.
- Visibility and render policy.
- Avatar, scale, panel side, dancing, and reduced motion.
- Persisted temperament.

The renderer derives mode age, event recency, outcome streak, last local interaction, life state, motion debt, and family repetition. No new tool names, prompt content, file paths, commands, outputs, approval details, or generic activity telemetry enter the bridge.

Protocol version 3 continues exact-key validation and canonical unsigned decimal strings. Existing revision, sequence, replay, and stale-message guarantees remain. A renderer recreation receives the latest snapshot and temperament but no historical one-shot events, transient emotion, or decision history.

## Event Coalescing and Expiration

The director keeps constant-space event state:

- The active behavior act.
- At most one pending highest-priority semantic event in total.
- The latest accepted global event sequence.

Repeated equivalent request events coalesce while the persistent snapshot already expresses the request. Ambient events are never queued. Expired completion or reaction opportunities are dropped rather than played late. Explicit dancing remains represented by persistent snapshot state, so losing a dance event cannot desynchronize the mode.

Critical state can interrupt immediately. A normal event may replace a lower-priority pending event but does not restart an already committed equivalent act. Completion callbacks remain generation-checked so canceled or avatar-old actions cannot mutate current behavior.

## Reduced Motion and Accessibility

Reduced motion is a semantic policy, not merely a global animation speed change.

- Dances, expansive gestures, continuous pointer following, and large head movement are disabled.
- Stable idles, slow semantic gaze, restrained blinking, expression, and small acknowledgments remain available.
- Each behavior definition supplies a procedural-only or subtle-motion fallback.
- A reduced-motion change immediately interrupts an incompatible action and settles safely.
- Paused or suspended animation does not accumulate a large time delta on resume.
- Functional state and native request controls remain fully available regardless of animation policy.

## Reliability and Security

- Manifest paths are bundled, allowlisted, relative, and validated before copying or loading.
- Production builds copy only manifest-listed assets rather than the entire public directory.
- Optional asset errors are bounded and content-free.
- All state values, scores, elapsed durations, and weights are checked for finiteness and clamped.
- Clocks are monotonic for runtime behavior. Wall-clock time is not required for personality.
- Randomness is seeded and injected; it cannot make an ineligible behavior eligible.
- Behavior trace entries contain only semantic modes, numeric state, motion IDs, and rejection reasons. They never contain task content and are disabled from persistent production storage.
- Renderer teardown cancels pending loading and behavior generations, removes listeners, stops mixers, and disposes avatar resources as it does today.
- No behavior can grant approval, submit input, start a tool, access the filesystem, navigate the WebView, or alter native session state.
- No remote asset source, eval-based behavior definition, or dynamically supplied manifest is permitted.

## Diagnostics

Development builds keep a fixed-size ring buffer of recent decisions. Each entry records:

- Monotonic timestamp.
- Cause and semantic mode.
- Life state before selection.
- Eligible and rejected behavior IDs with bounded reasons.
- Score components for the top candidates.
- Selected behavior and motion variant.
- Motion debt and relevant family cooldown.
- Completion, interruption, fallback, or asset-failure result.
- Life state after the act.

The existing development page gains manifest-driven audition controls and a compact current-state/last-decision view. A full timeline UI and serializable event-replay product are not required. Pure reducers, injected clocks, and seeded randomness provide deterministic test replay directly.

## Testing Strategy

### Manifest and asset tests

- Every one of the 52 VRMA files is represented exactly once.
- Every manifest path exists beneath the expected public root and is copied exactly once.
- IDs, roles, loop policies, fades, ranges, premises, availability, and bootstrap rules validate.
- Every enabled motion parses to exactly one finite, nonempty VRM animation.
- Both avatars can construct finite, nonempty clips for every enabled production motion.
- Repeatable idles satisfy the declared loop threshold.
- In-place root displacement remains inside the declared tolerance.
- Quarantined clips cannot enter production candidate sets.
- Production and Xcode inventories are generated from the same manifest and reject stray files such as `.DS_Store`.

### Unit tests

- Life-state integration remains finite, bounded, and stable across large and zero deltas.
- Traits bias selection without bypassing hard constraints.
- Every selected conspicuous act exposes a nonempty cause.
- Quiet presence remains eligible in every noncritical visible state.
- Critical events outrank ambient behavior and interrupt generation-safely.
- Equivalent events coalesce and stale events expire.
- Family cooldowns and motion debt prevent rapid cross-family animation storms.
- Pointer attention uses salience, dwell, and habituation rather than continuous refresh.
- Notice output precedes perform output for deliberate behavior.
- Perform completion applies state effects exactly once and selects the declared settle policy.
- Optional asset failure re-scores and falls back without failing runtime startup.
- Reduced motion cannot select an incompatible behavior or clip.
- Avatar replacement and disposal invalidate old loads, actions, and callbacks.
- A fixed seed and event sequence produce an identical decision sequence.

### Long-session simulations

Compressed deterministic scenarios cover several simulated hours of:

- Quiet ready state.
- Sustained working and streaming.
- Repeated short successes.
- A long successful task.
- Repeated failures and recovery.
- Persistent input or approval requests.
- Heavy pointer movement and repeated direct interaction.
- Dancing enabled and disabled.
- Visibility suspension and resume.
- Avatar replacement.
- Optional asset failures.
- Reduced motion.

The simulations measure visible acts per minute, quiet-presence ratio, high-intensity acts, repeated families, reaction latency, stale reactions, interruptions, gaze switching, state bounds, and motion debt.

Initial behavioral targets are:

- Quiet presence is at least 80 percent of neutral ready time and at least 95 percent of sustained working time.
- Autonomous high-intensity celebration and dance never occur without a major semantic or explicit cause.
- No motion family repeats within its declared cooldown unless a critical semantic event requires the only available fallback.
- No expired event produces a full-body reaction.
- State remains finite and within bounds for every tested seed.
- Reduced-motion simulations select no prohibited motion.

### Manual evaluation

For representative sessions, observers should be able to answer:

1. What did the character notice?
2. Why did it move?
3. What is it attending to now?
4. Was the reaction proportional?
5. Did the previous moment affect the next?
6. Did the character remain comfortable in peripheral vision?

Every enabled motion is auditioned on both avatars for framing, root drift, loop behavior, premise coherence, entry/exit quality, and expression/gaze compatibility before autonomous eligibility.

## Asset Packaging

The production and Xcode builds stop copying the entire `public` directory or maintaining hand-written asset arrays.

A shared Node asset helper reads and validates the JSON manifest, then copies only the two models and listed motion files into the requested output tree. It preserves the existing destination-safety, symlink, exact-inventory, byte-comparison, CSP, and remote-reference checks. The Xcode shell script remains a small defensive wrapper around this helper.

Production verification imports the same manifest to derive expected paths and hashes. Development-only HTML, tests, source maps, TypeScript, `.DS_Store`, unlisted public files, and `node_modules` remain forbidden from final resources.

## Delivery Sequence

### Milestone 1: asset foundation

- Add and validate the complete motion manifest.
- Replace production and Xcode hardcoded inventories with manifest-driven controlled copying.
- Add per-motion cached loading and optional-failure isolation.
- Construct avatar-specific clips and actions lazily.
- Add per-motion loop and fade policy.
- Make development audition controls manifest-driven.
- Curate every motion as enabled, explicit-only, or quarantined.

This milestone restores all build checks before changing character behavior.

### Milestone 2: embodied behavior core

- Persist bounded temperament and advance the bridge protocol.
- Add the pure life-state reducer.
- Replace random/continuous gaze with the attention controller.
- Narrow ambient scheduling to physiology.
- Introduce typed behavior definitions and notice-perform-settle execution.
- Replace direct event-to-clip mapping with constrained candidate selection.
- Add motion debt, cooldowns, event expiration, contextual idles, and aftereffects.
- Integrate every enabled motion family.

### Milestone 3: robustness and tuning

- Add the bounded decision trace and development view.
- Add deterministic long-session simulations.
- Complete reduced-motion substitution coverage.
- Test optional asset failures, avatar changes, suspension, and interruption under load.
- Audition every enabled motion on both avatars and adjust manifest metadata rather than controller branches.

## Deferred Enhancements

These may be reconsidered only after trace data or visual evaluation demonstrates a specific unmet need:

- Transition anchors beyond the initial neutral/expansive classification.
- Motion-specific safe cuts.
- Procedural breathing across all full-body clips.
- Upper-body additive gestures.
- Contact IK or inertialized blending.
- Drag and window-acceleration response.
- Screen-edge spatial behavior.
- Visual props.
- Familiarity, signature habits beyond seeded traits, or bounded preference learning.

Each deferred feature requires a separate design decision. None is assumed by this specification.

## Acceptance Criteria

The Embodied Life Core is complete when:

1. One validated manifest contains all 52 VRMA assets and drives runtime lookup, packaging, Xcode staging, verification, tests, and audition tooling.
2. Production and embedded checks pass with the new assets and reject unlisted files.
3. Runtime readiness depends only on the avatar and required bootstrap motions; any optional motion may fail without preventing startup.
4. Every conspicuous selected behavior has a recorded semantic, interaction, drive, or recovery cause.
5. Deliberate acts visibly follow notice, perform, and settle semantics without delaying functional UI.
6. Full-body motion, gaze, expression, blink, and speech layers have one unambiguous owner each.
7. Contextual idles and state aftereffects prevent immediate universal return to one neutral pose.
8. Quiet presence, motion debt, semantic suppression, and family cooldowns meet the long-session targets.
9. Pointer behavior is selective and habituating rather than continuous tracking.
10. Four persisted traits produce stable but bounded behavioral differences, while transient state and task history are not persisted.
11. Reduced motion excludes every prohibited action and retains clear semantic presentation.
12. Dances never hard-loop, premise-sensitive clips do not appear autonomously, and quarantined clips cannot be selected.
13. Asset errors, canceled generations, stale events, avatar changes, suspension, and renderer recovery cannot produce late or contradictory behavior.
14. No prompt, response, path, command, tool detail, approval content, credential, or raw activity history enters the renderer, trace, or temperament store.
15. All Swift tests, Character tests, TypeScript type-checking, production verification, embedded verification, deterministic simulations, and release builds pass.
