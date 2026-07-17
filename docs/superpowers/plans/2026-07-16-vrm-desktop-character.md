# VRM Desktop Character Implementation Plan

## Summary

Integrate the existing Three.js/VRM proof of concept as a transparent, locally bundled `WKWebView` character renderer controlled by the Swift application. Swift remains authoritative for session state, persistence, window management, interactions, and recovery; JavaScript owns rendering, animation blending, gaze, expressions, and frame scheduling.

Implementation uses the isolated `codex/vrm-desktop-character` worktree. After this shared contract is committed, native and web work proceed in separate worktrees and are reviewed and committed as cohesive, tested chunks.

## Frozen bridge contract

Protocol version `1` rejects unknown keys and malformed values.

- Snapshots contain `protocolVersion`, canonical unsigned-decimal-string `revision`, semantic `mode`, `isStreaming`, `hasActiveTool`, `reducedMotion`, `renderPolicy`, `avatar`, `scale`, and nullable `panelSide`.
- Modes are `offline`, `connecting`, `needsFolder`, `ready`, `working`, `needsApproval`, `needsInput`, `needsAttention`, `unknown`, and `error`.
- Render policies are `active`, `idle`, and `suspended`; avatars are `female` and `male`; scales are `small`, `medium`, and `large`; panel sides are `left`, `right`, or `null`.
- Pointer state is `null` or finite normalized `{x, y}` coordinates within `0...1`.
- Events contain `protocolVersion`, canonical unsigned-decimal-string `sequence`, and `importance`. Supported kinds are `turnCompleted`, `turnInterrupted`, `turnFailed`, `requestArrived`, and `explicitCelebration`.
- `turnCompleted` includes `completion: external | standard | celebrationArms | celebrationSnake`; `explicitCelebration` includes `dance: arms | snake`.
- Renderer callbacks are `ready(runtimeID, protocolVersion)`, `loadFailed(category, diagnostic)`, `contextLost`, `contextRestored`, and `reactionCompleted(sequence)`.
- The sole JavaScript command surface is `globalThis.desktopPetCharacter`, exposing `setSnapshot`, `dispatchEvent`, `setPointer`, and `dispose`.

Swift sends semantic state only. Prompts, responses, paths, tool contents, approval details, configuration, credentials, environment variables, raw errors, and protocol traffic never enter the renderer.

## Behavior and motion policy

| Native state | Character presentation |
| --- | --- |
| Offline | Subdued standing idle |
| Connecting | Standing idle with searching gaze |
| Needs folder | Standing idle looking toward the panel |
| Ready or unknown | Standing idle with ambient gaze and blinking |
| Working | Focused expression and gaze over the standing-idle placeholder |
| Streaming | Talking motion with restrained vowel pulses |
| Needs approval or attention | Surprised expression and panel-directed gaze |
| Needs input | Surprised expression and user-directed gaze |
| Error | Standing idle with sad expression near 0.35 weight |

`standing_idle.vrma` is the explicit temporary focused/thinking placeholder because no dedicated focused VRMA exists yet. `talking.vrma` is used only if its manual seam review passes; otherwise streaming uses standing idle plus procedural vowel pulses. The other catalog entries are `nod.vrma`, `head_shake.vrma`, `arms_dance.vrma`, and `snake_dance.vrma`. Replacing a placeholder is a catalog change, not a state-machine change.

The director allows one active and one priority-aware pending reaction. Initial hydration is silent, obsolete generations are canceled, and historical reactions never replay into a recreated web runtime. Swift owns the 20-second celebration eligibility threshold, 15-minute cooldown, and persisted dance alternation. Reduced Motion replaces large reactions with nods or restrained expressions.

Ambient behavior uses injectable time and randomness: blinks every 4–8 seconds with a 90/30/120 ms close/hold/open envelope, unattended gaze every 8–16 seconds for 1–2 seconds, pointer easing `1 - exp(-8 * delta)`, and speech weights between 0.15 and 0.30. Frame targets are a one-second 60 FPS burst, 30 FPS active, 15 FPS idle, and 0 FPS suspended; delta is capped at 0.1 seconds.

## Implementation sequence

Each production change follows red-green-refactor. Before every commit, run focused and relevant full tests, `git diff --check`, stage explicit paths, and inspect the staged diff.

### Native lane

1. Publish a presentation-neutral `PetPresentationState`, unique active tool tracking, and response revisions. Commit `feat: publish safe pet presentation state`.
2. Add exact protocol encoding and `CharacterStateAdapter`, including debounce, deduplication, ownership, and native reaction selection. Commit `feat: adapt pet session state for character renderer`.
3. Add versioned character preferences, normalized multi-display positioning, one-time legacy migration, and the 160×256, 220×352, and 280×448 sizes. Commit `feat: persist character preferences and placement`.
4. Add a nonpersistent hardened `WKWebView`, fixed JavaScript calls, constant-space command coalescing, strict callback/navigation validation, and bounded recovery. Commit `feat: host and recover local character renderer`.
5. Add the character panel, interaction overlay, coordinator, anchored native panel, status item, click-through recovery, and fallback UI. Commit `feat: coordinate desktop character interactions`.

### Web lane

1. Add strict protocol validation, behavior direction, deterministic ambient scheduling, priority, cancellation, and Reduced Motion. Commit `feat: add character behavior protocol and director`.
2. Extract production VRM playback around a declarative two-avatar/six-motion catalog, cleanup utilities, deterministic update order, and complete partial-failure disposal. Commit `refactor: harden VRM character playback`.
3. Add adaptive frame scheduling, low-power WebGL, pixel-ratio caps of 1.5/1.75/2, page/context lifecycle, spring reset, and idempotent disposal. Commit `feat: add adaptive character runtime lifecycle`.
4. Add a minimal production entry, restrictive local CSP, relative Vite build, and a verifier that rejects missing, duplicate, development, mapped, or remotely executable output. Preserve byte-identical VRMs even when their inert binary license metadata contains source URLs. Commit `build: add verified production character bundle`.

### Integration lane

1. Review and cherry-pick lane commits individually, running lane tests after each.
2. Add an offline, sandboxed Xcode resource pipeline that copies exactly one verified resource tree into the application bundle. Empirical verification showed that declaring `Character/node_modules` as a script input does not grant Xcode's user-script sandbox recursive access to the pinned TypeScript/Vite executables, so the final pipeline deliberately separates web compilation from native packaging: npm produces and byte-verifies three checked-in browser artifacts with stable names, while Xcode performs filesystem-only staging of those files plus the exact two models and six motions. Normal native builds therefore require neither Node nor `node_modules`, execute no package manager or network command, preserve user-script sandboxing, and retain the exact 11-file production inventory. Commit `build: package character renderer with desktop app`.
3. Wire application startup, coordinated shutdown, and fallback. Commit `feat: launch desktop app with VRM character`.
4. Document dependency bootstrap, development preview, production build, motion replacement, security boundaries, and recovery. Commit `docs: document desktop character workflow`.
5. Run focused security/lifecycle and behavior/performance reviews, fix accepted findings in separate tested commits, and perform whole-branch verification.

## Verification and acceptance

- Swift tests cover presentation privacy, active-tool resets, response revisions, exact event delivery, debounce, celebration persistence, positioning, panel placement, menu behavior, coalescing, navigation/callback rejection, recovery, fallback, retry, and shutdown.
- TypeScript tests cover strict/adversarial decoding, large decimal identifiers, behavior priority, cancellation, hydration, deterministic ambient behavior, Reduced Motion, frame transitions, context recovery, partial-load cleanup, disposal, and catalog/bundle integrity.
- Full verification runs the Swift suite, Character tests, TypeScript typecheck, development and production builds, bundle verification, Xcode app build, and `git diff --check`.
- Manual acceptance covers offline launch, all semantic states/reactions, talking-loop review, interactions, multi-display behavior, click-through recovery, page/WebGL/WebKit recovery, one production resource tree, and a 15-minute Instruments soak without monotonic resource growth.

## Defaults

- Medium avatar, animations enabled, click-through disabled, and system Reduced Motion respected.
- Native panel size 376×640, top-aligned beside the character with a 12-point gap.
- Renderer handshake timeout 20 seconds and context restoration timeout 10 seconds.
- One automatic web-process replacement; the budget resets only after 30 seconds of stable readiness or explicit Retry.
- No private WebKit APIs, runtime network access, remote executable references, raw task content, or asset-specific controller branches. Immutable VRM license/source metadata is not executable and remains hash-identical to the source assets.
