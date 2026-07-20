# Character renderer

This directory contains the Vite/TypeScript development harness and the
production WebView renderer for the repository's two VRM 1.0 avatars and VRMA
1.0 motion library.

## Install and run

Use Node.js 20.19 or newer; Node.js 22.12 or newer is also supported.

```sh
npm ci
npm run dev
```

Vite prints a local URL, normally `http://localhost:5173/`. The page starts with
the female avatar and Breathing Idle. It exposes the seven production-primary
motions plus all 38 audition-only motions for both avatars. The seven
quarantined motions are deliberately absent and cannot be requested through the
development catalog.

For a production-motion audition, select each avatar and review these seven
motions:

1. Breathing Idle
2. Acknowledging
3. Fist Pump
4. Hand Raising
5. Thinking
6. Thoughtful Head Shake
7. Weight Shift

Check semantic fit, feet and contact, framing, entry and exit poses, the shared
250 ms crossfade, one-shot return to Breathing Idle, and the idle loop seam.
Avatar changes and rapidly superseded one-shots must remain generation-safe and
must not reveal an old avatar or stale action.

The production panel is always 5:8. Its camera uses one shared 3% safety margin
for both avatars and every motion; there are no motion-specific camera offsets.
The integration gate samples actual skinned vertices for all seven production
motions on both avatars at that aspect and retains an exact-fit regression
control for Hand Raising.

## Canonical motion inventory

`motion-manifest.json` is the only handwritten motion inventory. Its 52 entries
are divided into:

- 7 `productionPrimary`
- 0 `productionExplicit`
- 38 `auditionOnly`
- 7 `quarantined`

The quarantined cohort is Idle Transition; the obsolete legacy standing idle,
talking, nod, and head-shake motions; and both legacy dances
(`arms_hip_hop_dance` and `snake_hip_hop_dance`). Dance A through Dance E are
audition-only. No dance is production-accessible, the macOS Dancing control is
hidden, and native always publishes `dancing: false` in protocol v3.

After changing the manifest or the locked cohorts in
`scripts/generate-motion-catalog.mjs`, regenerate the derived files and then
check their freshness:

```sh
npm run generate:motions
npm run check:motions
```

The generator owns these files; do not edit them directly:

- `src/motionCatalogTypes.generated.ts`
- `src/productionMotionCatalog.generated.ts`
- `src/developmentMotionCatalog.generated.ts`
- `src/quarantinedMotionCatalog.generated.ts`
- `production-motion-assets.txt`
- `XcodeCharacterInputs.xcfilelist`
- `XcodeCharacterOutputs.xcfilelist`

Validation requires exact manifest keys and release counts, safe unique relative
`.vrma` paths, a one-to-one physical-file inventory, one finite nonempty VRMA
animation per asset, humanoid-only production tracks, and the shared production
root/seam gates. Quarantined definitions have a generated type for auditability,
but neither the production runtime nor the development audition page imports
them as callable motions.

There is no asset-specific controller correction, dance-gate waiver,
root-motion stripping, per-file offset, or special fade. An asset that needs one
stays audition-only or quarantined until corrected and re-evaluated.

## Production inventory and verification

Production packages exactly two models and seven motions:

```text
models/female.vrm
models/male.vrm
motions-v2/Breathing Idle.vrma
motions-v2/Acknowledging.vrma
motions-v2/Fist Pump.vrma
motions-v2/Hand Raising.vrma
motions-v2/Thinking.vrma
motions-v2/Thoughtful Head Shake.vrma
motions-v2/Weight Shift.vrma
```

The native resource directory also contains the three reviewed renderer files:
`production.html`, `assets/character.js`, and `assets/production.css`. The Xcode
resource phase reads the generated line-oriented allowlist without Node.js and
stages only those 12 files. Its quoted line-by-line copy preserves paths that
contain spaces.

Production Vite builds disable public-directory copying and add only the exact
allowlisted assets. The verifier compares asset hashes with `public/` and rejects
unexpected files, non-production motion paths in JavaScript, source maps,
TypeScript, tests, development controls/pages, symlinks, and remote executable
references.

Run the complete gate:

```sh
npm run check
```

It checks generated motion files, runs Vitest, typechecks, builds the development
page, builds and verifies production, and proves that the tracked embedded
renderer is fresh. The production-only gate is:

```sh
npm run check:production
```

After renderer TypeScript, HTML, CSS, or build-configuration changes, regenerate
and verify the tracked browser artifacts:

```sh
npm run sync:embedded
npm run check:embedded
```

If `node_modules` is absent, run `npm ci`. Normal Xcode builds neither run Node
nor require `node_modules`; they stage the already-reviewed embedded files and
generated asset allowlist.

## Protocol v3

The native/WebView boundary rejects unknown or missing keys. Native calls three
renderer methods:

- `setSnapshot(snapshot)`
- `dispatchEvent(event)`
- `setPointer(pointerOrNull)`

Snapshot fields are exactly:

```text
protocolVersion: 3
revision: canonical unsigned decimal string
contextEpoch: canonical unsigned decimal string
mode: offline | connecting | needsFolder | ready | working |
      needsApproval | needsInput | needsAttention | unknown | error
isStreaming: boolean
hasActiveTool: boolean
reducedMotion: boolean
renderPolicy: active | idle | suspended
avatar: female | male
scale: small | medium | large
panelTarget: normalized top-origin { x, y } | null
dancing: false
```

Every event has `protocolVersion: 3`, canonical decimal-string `sequence`,
`contextEpoch`, and `occurredAtMilliseconds`, plus an `importance` of `ambient`,
`normal`, `attention`, or `critical`, and a `kind`. Kinds are `requestArrived`,
`turnCompleted` with a `completion` of `standard` or `external`, `turnFailed`,
`turnInterrupted`, and dormant `exceptionalSuccess`.
No native producer currently emits exceptional success, and elapsed duration
never synthesizes it.

Request events are accepted for at most 1.5 seconds; completion, failure,
interruption, and exceptional success for at most 4 seconds. Ingress converts
remaining wall-clock freshness into a monotonic expiry. Future, stale,
wrong-epoch, suspended, and latest-snapshot-incompatible events do not start an
act. Same-epoch snapshot replay preserves the pending event; an epoch change
clears semantic, pointer, and work state while preserving restlessness.

Pointer observations are `null` or exact normalized top-origin `{ x, y,
directInteraction }` objects. A latched direct interaction survives later
moves/exit until delivery and is consumed once; ordinary coordinate updates do
not refresh the attention hold.

The renderer announces readiness with exact envelope `{ kind: "ready",
runtimeID, protocolVersion: 3 }`. It may also send `loadFailed`, `contextLost`,
`contextRestored`, and `{ kind: "reactionCompleted", sequence }` with a canonical
decimal-string sequence. Playback internally reports generation-scoped
`started`, `finished`, or exactly-once `cancelled`.
Native receives `reactionCompleted` only after notice, requesting, perform (when
enabled), and settle have completed.

## Reduced motion

All 52 current manifest entries declare `reducedMotionSafe: false`. Reduced
motion is applied before avatar initialization when already enabled, and an
active change immediately cancels full-body playback, resets the humanoid to a
normalized static pose, and reports no current motion. Bounded blinking, smooth
speech mouth motion, semantic gaze, and restrained expressions continue.
Semantic acts still complete their non-body timing and native notification
contract without playing a VRMA; autonomous full-body opportunities are
suppressed.

## Failure and recovery

A required production motion or clip failure enters the existing native
fallback; the Codex session, panel, native menu, and pending requests remain
usable. **Retry Character** starts a bounded recovery attempt. **Open Panel**,
**Click Through**, **Pause Animations**, **Reduce Motion**, **Reset Position**,
and **Quit** remain native and independent of renderer health.

For a build-time failure, run `npm run check`. If embedded freshness fails, run
`npm run sync:embedded`, inspect its generated diff, and run the check again.
