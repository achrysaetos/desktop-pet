# Embodied Life Core Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn the 52 bundled VRMA files into a restrained, causal, stateful companion with persistent temperament, selective attention, contextual continuity, failure-isolated playback, and deterministic long-session behavior.

**Architecture:** A validated JSON motion manifest becomes the single authored asset inventory. Native Swift persists and publishes only bounded temperament and existing semantic facts through protocol v3. In TypeScript, pure life-state, attention, physiology, behavior-definition, and trace modules feed one stateful `BehaviorDirector`, which remains the only selector while `AnimationController` remains the only full-body playback owner.

**Tech Stack:** Swift 6, AppKit/WebKit, XCTest, TypeScript 6, Vite 8, Vitest 4, Three.js 0.180, `@pixiv/three-vrm` 3.5.5, `@pixiv/three-vrm-animation` 3.5.5, Node.js `^20.19.0 || >=22.12.0`.

## Global Constraints

- The bundled inventory is exactly two VRM avatars and 52 VRMA motions: six legacy motions, 41 `motions-v2` motions, and five `dances` motions.
- `Idle Transition` starts quarantined; `Texting` is explicit-only with a phone premise; `Listening To Music` is explicit-only with a music premise; all dances are one-shot and never hard-loop.
- No new runtime dependency or package is added.
- One component selects behavior (`BehaviorDirector`) and one component owns full-body playback (`AnimationController`).
- Every conspicuous behavior records a semantic, interaction, drive, or recovery cause. An ambient deadline only triggers reconsideration.
- Session state is exactly `energy`, `restlessness`, `engagement`, and `valence`; motion debt is one additional bounded `0...1` distraction value.
- Persisted temperament is exactly `vitality`, `curiosity`, `sociability`, `expressiveness`, and a UInt64 seed. Generated traits are in `0.35...0.65`; accepted persisted traits are finite values in `0...1`.
- Character bridge protocol version is 3. Revisions and sequences remain canonical UInt64 decimal strings, and temperament seed uses the same canonical wire format.
- The renderer receives no prompt, response, path, command, tool detail, approval content, credential, or raw activity history.
- Reduced motion disables dances, expansive gestures, continuous pointer tracking, and other incompatible motions while retaining stable idles, restrained blink/expression, slow semantic gaze, and subtle acknowledgments.
- Optional motion failure cannot prevent startup. At least one bootstrap idle is required; all other failures disable only the affected motion for that renderer lifetime.
- No motion graph, contact IK, inertialization, additive body pose, prop system, familiarity progression, preference learning, or LLM choreography is introduced.
- Production resources contain only allowlisted manifest assets and existing executable files; stray files such as `.DS_Store` remain forbidden.
- Xcode resource staging remains destination-safe, symlink-safe, exact-inventory, byte-checked, and reproducible.
- Each task follows TDD, ends with its focused tests passing, stages only its own files, and creates the exact commit listed in that task.

## Preflight Decision

The newly approved design says the Xcode staging shell should call a shared Node manifest helper. The earlier approved packaging contract and current tests require Xcode staging to run without a JavaScript toolchain. This plan recommends preserving the stronger reliability property:

- JSON remains the only authored inventory.
- A Node generator creates a tracked `generated-character-assets.sh` plus the Xcode input/output file lists.
- Xcode sources the generated shell inventory and never invokes Node.
- Tests regenerate into memory and fail if any tracked generated inventory differs from the JSON manifest.

This is the only execution decision requiring confirmation before Task 2. Task 1 is compatible with either outcome.

## File Structure

New focused files:

- `Character/motion-manifest.json` — authoritative avatar and motion metadata.
- `Character/src/motionManifest.ts` — strict browser/runtime parser and lookup facade.
- `Character/scripts/character-assets.mjs` — strict Node-side manifest validation, copying, hashing, and generated-inventory rendering.
- `Character/scripts/generate-character-assets.mjs` — deterministic CLI for tracked Xcode inventory artifacts.
- `Character/scripts/generated-character-assets.sh` — generated POSIX arrays consumed by Xcode staging.
- `Character/src/lifeState.ts` — pure bounded state integration and effects.
- `Character/src/attentionController.ts` — semantic/pointer salience, dwell, and habituation.
- `Character/src/behaviorDefinitions.ts` — typed semantic behavior data and manifest validation.
- `Character/src/decisionTrace.ts` — bounded development-only decision ring buffer.
- `Character/src/behaviorSimulation.test.ts` — compressed deterministic long-session acceptance scenarios.

Existing files retain their responsibilities:

- `catalog.ts` becomes a compatibility facade over validated manifest data.
- `AssetRepository` owns per-ID parsed VRMA loading and availability.
- `AnimationController` owns lazy per-avatar actions, loop/fade policy, generations, and disposal.
- `AmbientScheduler` retains its name but becomes physiology-only.
- `BehaviorDirector` owns arbitration and the notice/perform/settle state machine.
- `VrmBehaviorApplicator` applies presentation/physiology and forwards selected motions without choosing them.
- `CharacterStateAdapter` continues to publish native semantic facts and events.

---

### Task 1: Author and validate the complete motion manifest

**Files:**
- Create: `Character/motion-manifest.json`
- Create: `Character/src/motionManifest.ts`
- Create: `Character/src/motionManifest.test.ts`
- Modify: `Character/src/catalog.ts`
- Modify: `Character/src/catalog.test.ts`
- Modify: `Character/src/productionCatalog.test.ts`
- Modify: `Character/tsconfig.json`

**Interfaces:**
- Consumes: existing public paths beneath `Character/public`, existing `AvatarId`/`MotionId` catalog consumers.
- Produces:

```ts
export type MotionId = string;
export type AvatarId = "female" | "male";
export type MotionAvailability = "enabled" | "explicitOnly" | "quarantined";

export interface MotionDefinition {
  id: MotionId;
  label: string;
  path: string;
  family: string;
  role: "idle" | "gesture" | "dance";
  loop: "repeat" | "once";
  energy: number;
  intensity: number;
  fadeInMilliseconds: number;
  fadeOutMilliseconds: number;
  transitionClass: "neutral" | "expansive";
  rootPolicy: "inPlace";
  cooldownFamily: string;
  reducedMotionSafe: boolean;
  preload: "bootstrap" | "lazy";
  availability: MotionAvailability;
  premise: "none" | "phone" | "music";
}

export const AVATARS: readonly AvatarDefinition[];
export const MOTIONS: readonly MotionDefinition[];
export const DEFAULT_IDLE_MOTION_ID: MotionId;
export function parseMotionManifest(value: unknown): MotionManifest;
export function motionId(value: string): MotionId;
export function motionDefinition(id: MotionId): MotionDefinition;
export function bootstrapMotions(): readonly MotionDefinition[];
export function productionMotions(): readonly MotionDefinition[];
```

- [ ] **Step 1: Write failing parser and inventory tests**

Add exact assertions:

```ts
import rawManifest from "../motion-manifest.json";
import {
  AVATARS,
  DEFAULT_IDLE_MOTION_ID,
  MOTIONS,
  bootstrapMotions,
  parseMotionManifest,
  productionMotions,
} from "./motionManifest";

it("contains two avatars and all 52 unique VRMA paths", () => {
  expect(AVATARS.map(({ id }) => id)).toEqual(["female", "male"]);
  expect(MOTIONS).toHaveLength(52);
  expect(new Set(MOTIONS.map(({ id }) => id)).size).toBe(52);
  expect(new Set(MOTIONS.map(({ path }) => path)).size).toBe(52);
});

it("locks the required curation", () => {
  expect(DEFAULT_IDLE_MOTION_ID).toBe("standing_idle");
  expect(MOTIONS.find(({ id }) => id === "v2_idle_transition")?.availability)
    .toBe("quarantined");
  expect(MOTIONS.find(({ id }) => id === "v2_texting")).toMatchObject({
    availability: "explicitOnly",
    premise: "phone",
  });
  expect(MOTIONS.find(({ id }) => id === "v2_listening_to_music"))
    .toMatchObject({ availability: "explicitOnly", premise: "music" });
  expect(MOTIONS.filter(({ role }) => role === "dance"))
    .toHaveLength(7);
  expect(MOTIONS.filter(({ role }) => role === "dance").every(
    ({ loop, reducedMotionSafe }) => loop === "once" && !reducedMotionSafe,
  )).toBe(true);
  expect(bootstrapMotions().every(
    ({ availability, premise }) => availability === "enabled" && premise === "none",
  )).toBe(true);
  expect(productionMotions().some(({ availability }) => availability === "quarantined"))
    .toBe(false);
});

it.each([
  ["duplicate IDs", duplicateMotion(rawManifest)],
  ["traversal", replacePath(rawManifest, "../escape.vrma")],
  ["URL", replacePath(rawManifest, "https://example.com/a.vrma")],
  ["bad extension", replacePath(rawManifest, "motions/a.glb")],
  ["bad bootstrap premise", replaceBootstrapPremise(rawManifest, "phone")],
])("rejects %s", (_label, value) => {
  expect(() => parseMotionManifest(value)).toThrow();
});

function mutateManifest(
  value: typeof rawManifest,
  mutate: (copy: typeof rawManifest) => void,
): unknown {
  const copy = structuredClone(value);
  mutate(copy);
  return copy;
}

function duplicateMotion(value: typeof rawManifest): unknown {
  return mutateManifest(value, (copy) => {
    copy.motions[1]!.id = copy.motions[0]!.id;
  });
}

function replacePath(value: typeof rawManifest, path: string): unknown {
  return mutateManifest(value, (copy) => {
    copy.motions[0]!.path = path;
  });
}

function replaceBootstrapPremise(
  value: typeof rawManifest,
  premise: "phone" | "music",
): unknown {
  return mutateManifest(value, (copy) => {
    const motion = copy.motions.find(({ preload }) => preload === "bootstrap")!;
    motion.premise = premise;
  });
}
```

- [ ] **Step 2: Run the tests and verify they fail**

Run:

```bash
cd Character
npm test -- src/motionManifest.test.ts src/catalog.test.ts src/productionCatalog.test.ts
```

Expected: FAIL because `motionManifest.ts` and `motion-manifest.json` do not exist and the catalog still has six motions.

- [ ] **Step 3: Add the manifest and strict TypeScript parser**

Set `"resolveJsonModule": true` in `tsconfig.json`. Import the JSON into `motionManifest.ts`, reject unknown root and entry keys with the existing exact-key style, validate all enums and finite ranges, build immutable arrays/maps, and return branded IDs only after validation.

Use these IDs and physical paths exactly:

```text
standing_idle=motions/standing_idle.vrma
talking=motions/talking.vrma
nod=motions/thoughtful_head_nod.vrma
head_shake=motions/thoughtful_head_shake.vrma
arms_dance=motions/arms_hip_hop_dance.vrma
snake_dance=motions/snake_hip_hop_dance.vrma
v2_acknowledging=motions-v2/Acknowledging.vrma
v2_bashful=motions-v2/Bashful.vrma
v2_bored=motions-v2/Bored.vrma
v2_breathing_idle=motions-v2/Breathing Idle.vrma
v2_cheering=motions-v2/Cheering.vrma
v2_clapping=motions-v2/Clapping.vrma
v2_excited=motions-v2/Excited.vrma
v2_fist_pump=motions-v2/Fist Pump.vrma
v2_hand_raising=motions-v2/Hand Raising.vrma
v2_happy=motions-v2/Happy.vrma
v2_happy_idle=motions-v2/Happy Idle.vrma
v2_head_nod_yes=motions-v2/Head Nod Yes.vrma
v2_idle=motions-v2/Idle.vrma
v2_idle_transition=motions-v2/Idle Transition.vrma
v2_lengthy_head_nod=motions-v2/Lengthy Head Nod.vrma
v2_listening_to_music=motions-v2/Listening To Music.vrma
v2_look_around=motions-v2/Look Around.vrma
v2_looking=motions-v2/Looking.vrma
v2_looking_behind=motions-v2/Looking Behind.vrma
v2_looking_down=motions-v2/Looking Down.vrma
v2_neck_stretching=motions-v2/Neck Stretching.vrma
v2_plotting=motions-v2/Plotting.vrma
v2_pouting=motions-v2/Pouting.vrma
v2_quick_formal_bow=motions-v2/Quick Formal Bow.vrma
v2_reacting=motions-v2/Reacting.vrma
v2_relieved_sigh=motions-v2/Relieved Sigh.vrma
v2_salute=motions-v2/Salute.vrma
v2_shaking_head_no=motions-v2/Shaking Head No.vrma
v2_shoulder_rubbing=motions-v2/Shoulder Rubbing.vrma
v2_standard_idle=motions-v2/Standard Idle.vrma
v2_standing_greeting=motions-v2/Standing Greeting.vrma
v2_talking=motions-v2/Talking.vrma
v2_thankful=motions-v2/Thankful.vrma
v2_texting=motions-v2/Texting.vrma
v2_thinking=motions-v2/Thinking.vrma
v2_thoughtful_head_nod=motions-v2/Thoughtful Head Nod.vrma
v2_thoughtful_head_shake=motions-v2/Thoughtful Head Shake.vrma
v2_victory=motions-v2/Victory.vrma
v2_weight_shift=motions-v2/Weight Shift.vrma
v2_wiping_sweat=motions-v2/Wiping Sweat.vrma
v2_yawn=motions-v2/Yawn.vrma
dance_a=dances/Dance A.vrma
dance_b=dances/Dance B.vrma
dance_c=dances/Dance C.vrma
dance_d=dances/Dance D.vrma
dance_e=dances/Dance E.vrma
```

Manifest conventions:

- Repeatable idle motions: `standing_idle`, `v2_breathing_idle`, `v2_happy_idle`, `v2_idle`, `v2_standard_idle`.
- Bootstrap motions: `standing_idle`, `nod`, `head_shake`, `v2_hand_raising`.
- Reduced-motion-safe motions: the five repeatable idles, `nod`, `v2_acknowledging`, and `v2_head_nod_yes`.
- Dance role: `arms_dance`, `snake_dance`, and `dance_a` through `dance_e`.
- Expansive transition class: all dances plus `v2_cheering`, `v2_excited`, `v2_clapping`, and `v2_victory`.
- Idle-role entries use energy `0.2`, intensity `0.15`, and 250/250 millisecond fades.
- Dances use energy `0.9`, intensity `1`, and 350/350 millisecond fades.
- Other gestures use 200/250 millisecond fades. Family energy/intensity pairs are: speak `0.35/0.35`, acknowledge `0.25/0.25`, recover `0.35/0.35`, cognitive `0.30/0.30`, survey `0.30/0.30`, self-adjust `0.35/0.35`, social `0.45/0.50`, attention `0.45/0.50`, celebrate `0.70/0.80`, and play `0.40/0.45`.
- All entries use `rootPolicy: "inPlace"`; all unspecified entries are enabled, lazy, premise-free, and one-shot.

Assign every motion to exactly one family:

```text
idle: standing_idle, v2_breathing_idle, v2_happy_idle, v2_idle, v2_standard_idle
speak: talking, v2_talking
acknowledge: nod, v2_acknowledging, v2_head_nod_yes, v2_lengthy_head_nod, v2_thoughtful_head_nod
recover: head_shake, v2_shaking_head_no, v2_thoughtful_head_shake, v2_pouting, v2_wiping_sweat, v2_relieved_sigh
dance: arms_dance, snake_dance, dance_a, dance_b, dance_c, dance_d, dance_e
celebrate: v2_cheering, v2_clapping, v2_excited, v2_fist_pump, v2_happy, v2_victory
attention: v2_hand_raising, v2_reacting
social: v2_bashful, v2_quick_formal_bow, v2_salute, v2_standing_greeting, v2_thankful
cognitive: v2_plotting, v2_thinking
survey: v2_look_around, v2_looking, v2_looking_behind, v2_looking_down
self-adjust: v2_bored, v2_idle_transition, v2_neck_stretching, v2_shoulder_rubbing, v2_weight_shift, v2_yawn
play: v2_listening_to_music, v2_texting
```

Replace the authored arrays in `catalog.ts` with re-exports plus `avatarDefinition`, `motionDefinition`, and the default idle constant. Keep derived compatibility exports `PERSISTENT_MOTION_ID`, `ONE_SHOT_MOTION_IDS`, and `persistentMotionFor()` until Tasks 4 and 10 migrate their consumers; they must derive from manifest metadata rather than repeat IDs.

- [ ] **Step 4: Run focused tests and type-check**

Run:

```bash
cd Character
npm test -- src/motionManifest.test.ts src/catalog.test.ts src/productionCatalog.test.ts
npm run typecheck
```

Expected: all focused tests PASS and TypeScript exits 0.

- [ ] **Step 5: Commit the manifest chunk**

```bash
git add Character/motion-manifest.json Character/tsconfig.json \
  Character/src/motionManifest.ts Character/src/motionManifest.test.ts \
  Character/src/catalog.ts Character/src/catalog.test.ts \
  Character/src/productionCatalog.test.ts
git commit -m "feat: add complete character motion manifest"
```

---

### Task 2: Make production and Xcode packaging manifest-driven

**Files:**
- Create: `Character/scripts/character-assets.mjs`
- Create: `Character/scripts/character-assets.test.mjs`
- Create: `Character/scripts/generate-character-assets.mjs`
- Create: `Character/scripts/generated-character-assets.sh`
- Modify: `Character/scripts/build-xcode-resources.sh`
- Modify: `Character/scripts/build-xcode-resources.test.mjs`
- Modify: `Character/scripts/verify-production-build.mjs`
- Modify: `Character/scripts/verify-production-build.test.mjs`
- Modify: `Character/scripts/production-contract.test.mjs`
- Modify: `Character/vite.production.config.ts`
- Modify: `Character/package.json`
- Modify: `Character/XcodeCharacterInputs.xcfilelist`
- Modify: `Character/XcodeCharacterOutputs.xcfilelist`

**Interfaces:**
- Consumes: Task 1 `motion-manifest.json` schema and exact asset paths.
- Produces:

```js
export async function loadValidatedManifest({ manifestPath, publicRoot });
export function manifestAssetPaths(manifest);
export async function copyManifestAssets({ manifest, publicRoot, destinationRoot });
export async function verifyExactAssetInventory({ manifest, publicRoot, destinationRoot });
export function renderShellInventory(manifest);
export function renderXcodeInputs(manifest);
export function renderXcodeOutputs(manifest);
```

- [ ] **Step 1: Write failing helper, verifier, and Xcode freshness tests**

Tests must assert:

```js
const manifest = await loadValidatedManifest({ manifestPath, publicRoot });
expect(manifest.motions).toHaveLength(52);
expect(manifestAssetPaths(manifest)).toHaveLength(54);
await copyManifestAssets({ manifest, publicRoot, destinationRoot });
expect(await listFiles(destinationRoot)).toEqual(manifestAssetPaths(manifest));
await expect(copyManifestAssets({
  manifest: withPath(manifest, "../escape.vrma"),
  publicRoot,
  destinationRoot,
})).rejects.toThrow("unsafe asset path");

function withPath(manifest, path) {
  const copy = structuredClone(manifest);
  copy.motions[0].path = path;
  return copy;
}

async function listFiles(root, prefix = "") {
  const result = [];
  for (const entry of await readdir(root, { withFileTypes: true })) {
    const relative = `${prefix}${entry.name}`;
    if (entry.isDirectory()) {
      result.push(...await listFiles(join(root, entry.name), `${relative}/`));
    } else {
      result.push(relative);
    }
  }
  return result.sort();
}
```

Extend production verification to expect 52 motions and reject `.DS_Store`. Extend the Xcode staging fixture to generate all manifest files and assert that the staged tree is exactly embedded HTML/CSS/JS plus 54 catalog assets.

The freshness test runs the generator in `--check` mode and expects exit 0. It mutates one generated line in a temporary fixture and expects a nonzero exit with `Generated character asset inventory is stale.`

- [ ] **Step 2: Run focused tests and verify failure**

```bash
cd Character
npm test -- scripts/character-assets.test.mjs \
  scripts/verify-production-build.test.mjs \
  scripts/build-xcode-resources.test.mjs \
  scripts/production-contract.test.mjs
```

Expected: FAIL because the helper/generator does not exist and hardcoded six-motion inventories remain.

- [ ] **Step 3: Implement strict shared Node asset functions**

`character-assets.mjs` must parse JSON, require exact root/entry keys, reject nonregular files and symlinks with `lstat`, resolve every source beneath `publicRoot`, copy with `COPYFILE_EXCL` semantics into a fresh destination, compare bytes, and verify the exact recursive inventory. `manifestAssetPaths()` returns avatars followed by motions, sorted for deterministic output.

Set Vite production `publicDir: false` and `copyPublicDir: false`. Append this controlled copy after Vite:

```json
"build:production": "npm run typecheck && vite build --config vite.production.config.ts --configLoader native && node scripts/generate-character-assets.mjs --copy dist-production"
```

`verify-production-build.mjs` imports `loadValidatedManifest()` and derives all expected static files and hashes from the manifest. Delete `EXPECTED_MODELS` and `EXPECTED_MOTIONS`.

- [ ] **Step 4: Implement the selected Xcode staging policy**

Recommended no-Node Xcode implementation:

```bash
SCRIPT_DIRECTORY="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIRECTORY/generated-character-assets.sh"
```

The generated file defines only quoted `catalog_directories` and `catalog_files` arrays. The existing shell retains destination guards, symlink checks, `cmp -s`, exact recursive inventory, and directory/file validation. `generate-character-assets.mjs` renders that shell file plus both xcfilelists deterministically from the JSON manifest. Its `--check` mode compares rendered strings without writing.

Do not run Node, npm, Vite, or TypeScript from `build-xcode-resources.sh` under the recommended policy.

- [ ] **Step 5: Regenerate inventories and run packaging checks**

```bash
cd Character
node scripts/generate-character-assets.mjs
npm test -- scripts/character-assets.test.mjs \
  scripts/verify-production-build.test.mjs \
  scripts/build-xcode-resources.test.mjs \
  scripts/production-contract.test.mjs
npm run check:production
npm run sync:embedded
npm run check:embedded
```

Expected: tests PASS; production verifies 52 motions; embedded freshness remains PASS.

- [ ] **Step 6: Commit the packaging chunk**

```bash
git add Character/motion-manifest.json Character/package.json \
  Character/vite.production.config.ts Character/scripts/character-assets.mjs \
  Character/scripts/character-assets.test.mjs \
  Character/scripts/generate-character-assets.mjs \
  Character/scripts/generated-character-assets.sh \
  Character/scripts/build-xcode-resources.sh \
  Character/scripts/build-xcode-resources.test.mjs \
  Character/scripts/verify-production-build.mjs \
  Character/scripts/verify-production-build.test.mjs \
  Character/scripts/production-contract.test.mjs \
  Character/XcodeCharacterInputs.xcfilelist \
  Character/XcodeCharacterOutputs.xcfilelist \
  Character/Embedded/assets/character.js
git commit -m "build: package character assets from the manifest"
```

---

### Task 3: Load bootstrap and optional motions independently

**Files:**
- Modify: `Character/src/assetRepository.ts`
- Modify: `Character/src/assetRepository.test.ts`

**Interfaces:**
- Consumes: Task 1 `MotionId`, `motionDefinition()`, and `bootstrapMotions()`.
- Produces:

```ts
export type MotionLoadStatus = "unrequested" | "loading" | "loaded" | "unavailable";

export interface MotionAssetLoading {
  loadBootstrap(): Promise<void>;
  loadMotion(id: MotionId): Promise<VRMAnimation | null>;
  motionStatus(id: MotionId): MotionLoadStatus;
}
```

- [ ] **Step 1: Replace eager-loading tests with per-motion failure-isolation tests**

```ts
it("coalesces one motion request and caches success", async () => {
  const first = repository.loadMotion(motionId("v2_thinking"));
  const concurrent = repository.loadMotion(motionId("v2_thinking"));
  expect(concurrent).toBe(first);
  await expect(first).resolves.toBe(animation);
  expect(loadAsync).toHaveBeenCalledOnce();
  expect(repository.motionStatus(motionId("v2_thinking"))).toBe("loaded");
});

it("marks one lazy failure unavailable without poisoning another motion", async () => {
  await expect(repository.loadMotion(motionId("dance_a"))).resolves.toBeNull();
  await expect(repository.loadMotion(motionId("standing_idle"))).resolves.toBe(animation);
  expect(repository.motionStatus(motionId("dance_a"))).toBe("unavailable");
  expect(repository.motionStatus(motionId("standing_idle"))).toBe("loaded");
});

it("rejects bootstrap when a required motion fails", async () => {
  await expect(repository.loadBootstrap()).rejects.toThrow("bootstrap motion");
});
```

- [ ] **Step 2: Run the focused test and verify failure**

```bash
cd Character
npm test -- src/assetRepository.test.ts
```

Expected: FAIL because only `loadMotions()` exists.

- [ ] **Step 3: Implement cached per-ID loading**

Use one map of `{ status, promise }` per motion ID. `loadMotion()` validates exactly one `VRMAnimation`. Optional failure catches the bounded local error, stores `unavailable`, and resolves `null`; `loadBootstrap()` calls all bootstrap IDs and throws if any resolves `null`. Repository recreation remains the retry boundary.

Keep `loadMotions()` as a temporary compatibility adapter for the unchanged controller in this commit: it awaits every production motion through `loadMotion()`, excludes unavailable optional entries from its returned map, and rejects only when a bootstrap entry is absent. Task 4 deletes this adapter when the controller adopts the per-ID API.

Do not evict parsed animations: the manifest is finite at 52 entries and the parsed data is shared across avatar changes.

- [ ] **Step 4: Run focused tests and type-check**

```bash
cd Character
npm test -- src/assetRepository.test.ts
npm run typecheck
npm run sync:embedded
npm run check:embedded
```

Expected: PASS.

- [ ] **Step 5: Commit the repository chunk**

```bash
git add Character/src/assetRepository.ts Character/src/assetRepository.test.ts \
  Character/Embedded/assets/character.js
git commit -m "refactor: isolate character motion loading"
```

---

### Task 4: Create avatar actions lazily and honor manifest playback policy

**Files:**
- Modify: `Character/src/animationController.ts`
- Modify: `Character/src/animationController.test.ts`
- Modify: `Character/src/threeVrmPlayback.test.ts`
- Modify: `Character/src/playbackHardening.test.ts`
- Modify: `Character/src/characterBehaviorIntegration.test.ts`

**Interfaces:**
- Consumes: Task 3 `AnimationAssets` and Task 1 motion loop/fade metadata.
- Produces:

```ts
export type MotionPlaybackResult = "started" | "unavailable" | "superseded";

export interface AnimationAssets extends MotionAssetLoading {
  loadAvatar(id: AvatarId): Promise<VRM>;
}

requestMotion(
  id: MotionId,
  onFinished?: () => void,
): Promise<MotionPlaybackResult>;
```

- [ ] **Step 1: Write failing lazy action and playback-policy tests**

Cover:

```ts
await controller.initialize("female");
expect(createdClips.map(({ id }) => id)).toEqual(["standing_idle"]);

await expect(controller.requestMotion(motionId("v2_thinking")))
  .resolves.toBe("started");
expect(createdClips.map(({ id }) => id)).toEqual([
  "standing_idle",
  "v2_thinking",
]);

await expect(controller.requestMotion(motionId("dance_a")))
  .resolves.toBe("unavailable");
expect(controller.snapshot.motion).toBe("v2_thinking");
```

Add tests that a late motion load after avatar replacement returns `superseded`, every dance action uses `LoopOnce`, the fade duration is `max(source.fadeOutMilliseconds, target.fadeInMilliseconds) / 1000`, reused IDs do not create duplicate clips, and disposal uncaches every lazily created clip.

- [ ] **Step 2: Run focused tests and verify failure**

```bash
cd Character
npm test -- src/animationController.test.ts src/threeVrmPlayback.test.ts \
  src/playbackHardening.test.ts src/characterBehaviorIntegration.test.ts
```

Expected: FAIL because initialization still loads/builds every action and `requestMotion()` is synchronous.

- [ ] **Step 3: Implement `ensureAction()` and async generation ownership**

Make `PlaybackBundle.clips` and `.actions` internal mutable caches. `initialize()` awaits `loadBootstrap()`, loads the avatar, creates only the default idle action, and starts it. `ensureAction(id, avatarGeneration)` loads the parsed animation, rechecks avatar and playback generations, validates the constructed clip, inserts it once, and returns `null` for unavailable or superseded work.

Preserve the current one-shot completion listener, pending-latest request behavior, transactional avatar replacement, and deep disposal. A failed optional request leaves current playback untouched.

Use manifest `loop` rather than role to set `LoopRepeat`/`LoopOnce`. Use manifest fade metadata rather than `FADE_DURATION`. A one-shot returns to the director-selected persistent idle and never hard-loops.

Delete the temporary `loadMotions()` compatibility adapter from Task 3 after every controller and test harness consumes `loadBootstrap()` plus `loadMotion(id)`.

- [ ] **Step 4: Run focused tests and type-check**

```bash
cd Character
npm test -- src/animationController.test.ts src/threeVrmPlayback.test.ts \
  src/playbackHardening.test.ts src/characterBehaviorIntegration.test.ts
npm run typecheck
npm run sync:embedded
npm run check:embedded
```

Expected: PASS.

- [ ] **Step 5: Commit the playback chunk**

```bash
git add Character/src/animationController.ts \
  Character/src/animationController.test.ts \
  Character/src/threeVrmPlayback.test.ts \
  Character/src/playbackHardening.test.ts \
  Character/src/characterBehaviorIntegration.test.ts \
  Character/Embedded/assets/character.js
git commit -m "feat: create character motion actions lazily"
```

---

### Task 5: Persist bounded temperament without losing existing preferences

**Files:**
- Modify: `DesktopPet/Character/CharacterPreferences.swift`
- Modify: `DesktopPet/Character/CharacterPlacement.swift`
- Modify: `DesktopPetTests/CharacterPreferencesTests.swift`

**Interfaces:**
- Consumes: existing version-one preference JSON under `pet.character.preferences.v1`.
- Produces:

```swift
struct CharacterTemperament: Codable, Equatable, Sendable {
    let vitality: Double
    let curiosity: Double
    let sociability: Double
    let expressiveness: Double
    let seed: UInt64
}

protocol CharacterTemperamentGenerating: Sendable {
    func makeTemperament() -> CharacterTemperament
}
```

- [ ] **Step 1: Write failing v1 migration, validation, and reset tests**

Create an exact version-one JSON fixture containing every existing field. Assert that loading preserves position, screen, avatar, scale, click-through, paused animation, reduced motion, celebration time, and next dance; generates traits inside `0.35...0.65`; writes version two back to the same key; and never changes temperament during `resetLaunchControls()`.

Add v2 round-trip and malformed tests for NaN/infinity/out-of-range traits. Use a deterministic fake generator returning:

```swift
CharacterTemperament(
    vitality: 0.41,
    curiosity: 0.47,
    sociability: 0.53,
    expressiveness: 0.59,
    seed: 7
)
```

- [ ] **Step 2: Run focused XCTest and verify failure**

```bash
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CharacterPreferencesTests
```

Expected: FAIL because temperament and v1-to-v2 decoding do not exist.

- [ ] **Step 3: Implement explicit preference migration**

Set `CharacterPreferences.version = 2` and add nonoptional temperament. Decode the version key first. Decode v2 directly after validating finite `0...1` traits. Decode v1 through a private DTO, preserve every old value, call the injected generator once, and save v2 only after successful construction. Retain `UserDefaultsCharacterPreferencesStore.key` so existing users are found.

Default generated values use `SystemRandomNumberGenerator` and map uniformly into `0.35...0.65`; seed uses one UInt64 draw. Tests inject the fake generator.

- [ ] **Step 4: Run focused XCTest**

Run the Step 2 command again. Expected: PASS.

- [ ] **Step 5: Commit the persistence chunk**

```bash
git add DesktopPet/Character/CharacterPreferences.swift \
  DesktopPet/Character/CharacterPlacement.swift \
  DesktopPetTests/CharacterPreferencesTests.swift
git commit -m "feat: persist bounded character temperament"
```

---

### Task 6: Advance the native and renderer bridge atomically to protocol v3

**Files:**
- Modify: `DesktopPet/Character/CharacterProtocol.swift`
- Modify: `DesktopPet/Character/CharacterStateAdapter.swift`
- Modify: `DesktopPet/Character/CharacterCoordinator.swift`
- Modify: `DesktopPetTests/CharacterProtocolTests.swift`
- Modify: `DesktopPetTests/CharacterStateAdapterTests.swift`
- Modify: `DesktopPetTests/CharacterCommandQueueTests.swift`
- Modify: `DesktopPetTests/CharacterWebViewHostTests.swift`
- Modify: `DesktopPetTests/CharacterRuntimeHostedTests.swift`
- Modify: `Character/src/protocol.ts`
- Modify: `Character/src/protocol.test.ts`
- Modify: `Character/src/production.ts`
- Modify snapshot/event fixtures in: `Character/src/behaviorDirector.test.ts`
- Modify snapshot/event fixtures in: `Character/src/characterRuntime.test.ts`
- Modify snapshot/event fixtures in: `Character/src/characterBehaviorIntegration.test.ts`

**Interfaces:**
- Consumes: Task 5 `CharacterTemperament`.
- Produces required nested wire data:

```ts
export interface CharacterTemperament {
  vitality: number;
  curiosity: number;
  sociability: number;
  expressiveness: number;
  seed: bigint;
}

export interface CharacterSnapshot {
  protocolVersion: 3;
  revision: bigint;
  mode: CharacterMode;
  isStreaming: boolean;
  hasActiveTool: boolean;
  reducedMotion: boolean;
  renderPolicy: RenderPolicy;
  avatar: CharacterAvatar;
  scale: CharacterScale;
  panelSide: PanelSide;
  dancing: boolean;
  temperament: CharacterTemperament;
}
```

- [ ] **Step 1: Write failing exact-wire and parser tests**

Swift expected snapshot includes:

```swift
"protocolVersion": 3,
"temperament": [
    "vitality": 0.41,
    "curiosity": 0.47,
    "sociability": 0.53,
    "expressiveness": 0.59,
    "seed": "7",
]
```

TypeScript parser tests accept the equivalent nested object and reject protocol 2, missing/extra temperament keys, null/array temperament, nonnumber/NaN/infinite/out-of-range traits, and signed/leading-zero/overflow seeds. All existing event variants become version 3 without new content.

Add a state-adapter test that a temperament-only configuration change increments revision and publishes the v3 snapshot before a terminal/request event. Add command-queue/host coverage that renderer recreation replays the latest snapshot/temperament but no historical event.

- [ ] **Step 2: Run focused Swift and TypeScript tests and verify failure**

```bash
cd Character
npm test -- src/protocol.test.ts src/characterRuntime.test.ts \
  src/behaviorDirector.test.ts src/characterBehaviorIntegration.test.ts
cd ..
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO \
  -only-testing:DesktopPetTests/CharacterProtocolTests \
  -only-testing:DesktopPetTests/CharacterStateAdapterTests \
  -only-testing:DesktopPetTests/CharacterCommandQueueTests \
  -only-testing:DesktopPetTests/CharacterWebViewHostTests
```

Expected: FAIL on protocol version and missing temperament.

- [ ] **Step 3: Implement native v3 publication**

Set `CharacterProtocol.version = 3`. Add temperament to `CharacterSnapshotConfiguration`, `SnapshotContent`, `CharacterSnapshot`, coding keys, exact decoding, encoding, and property-list conversion. `CharacterCoordinator.snapshotConfiguration()` copies temperament only from current preferences. No behavior state or telemetry is added.

Nested decoding requires exactly five keys, traits finite in `0...1`, and seed through `CanonicalUInt64`. Existing snapshot-before-event ordering, revision, sequence, deduplication, and no-historical-event replay remain unchanged.

- [ ] **Step 4: Implement renderer v3 parsing and callback version**

In `protocol.ts`, require the former root keys plus `temperament`, parse its exact five keys, clamp nothing, reject invalid values, and convert the canonical seed to bigint. Require version 3 for every event. Update `production.ts` `NativeEnvelope` and both ready messages to version 3. Update all typed fixtures to use this stable temperament:

```ts
const temperament = {
  vitality: 0.41,
  curiosity: 0.47,
  sociability: 0.53,
  expressiveness: 0.59,
  seed: 7n,
} as const;
```

- [ ] **Step 5: Run focused tests and both type systems**

Run Step 2 commands again, then:

```bash
cd Character
npm run typecheck
npm run sync:embedded
npm run check:embedded
```

Expected: all focused tests PASS and type-check exits 0.

- [ ] **Step 6: Commit the atomic bridge chunk**

```bash
git add DesktopPet/Character/CharacterProtocol.swift \
  DesktopPet/Character/CharacterStateAdapter.swift \
  DesktopPet/Character/CharacterCoordinator.swift \
  DesktopPetTests/CharacterProtocolTests.swift \
  DesktopPetTests/CharacterStateAdapterTests.swift \
  DesktopPetTests/CharacterCommandQueueTests.swift \
  DesktopPetTests/CharacterWebViewHostTests.swift \
  DesktopPetTests/CharacterRuntimeHostedTests.swift \
  Character/src/protocol.ts Character/src/protocol.test.ts \
  Character/src/production.ts Character/src/behaviorDirector.test.ts \
  Character/src/characterRuntime.test.ts \
  Character/src/characterBehaviorIntegration.test.ts \
  Character/Embedded/assets/character.js
git commit -m "feat: bridge character temperament with protocol v3"
```

---

### Task 7: Add the pure four-value life-state reducer

**Files:**
- Create: `Character/src/lifeState.ts`
- Create: `Character/src/lifeState.test.ts`

**Interfaces:**
- Consumes: protocol v3 `CharacterSnapshot` and temperament.
- Produces:

```ts
export interface LifeState {
  energy: number;
  restlessness: number;
  engagement: number;
  valence: number;
}

export interface LifeEffect {
  energy?: number;
  restlessness?: number;
  engagement?: number;
  valence?: number;
}

export function initialLifeState(snapshot: CharacterSnapshot): LifeState;
export function advanceLifeState(
  previous: LifeState,
  input: { elapsedSeconds: number; snapshot: CharacterSnapshot; quiet: boolean },
): LifeState;
export function applyLifeEffect(previous: LifeState, effect: LifeEffect): LifeState;
```

- [ ] **Step 1: Write failing bounded reducer tests**

Tests cover zero, negative, NaN, infinity, and huge elapsed values; quiet ready time restores energy and raises restlessness; working raises engagement; success/failure effects change valence; and valence decays toward zero without crossing it.

```ts
expect(advanceLifeState(state, {
  elapsedSeconds: 60,
  snapshot: readySnapshot,
  quiet: true,
})).toMatchObject({
  energy: expect.any(Number),
  restlessness: expect.any(Number),
});
expect(Object.values(result).every(Number.isFinite)).toBe(true);
expect(result.energy).toBeGreaterThanOrEqual(0);
expect(result.energy).toBeLessThanOrEqual(1);
```

- [ ] **Step 2: Run the focused test and verify failure**

```bash
cd Character
npm test -- src/lifeState.test.ts
```

Expected: FAIL because the module does not exist.

- [ ] **Step 3: Implement deterministic bounded integration**

Clamp elapsed time to `0...60` seconds. Initialize energy as `0.35 + 0.5 * vitality`, restlessness `0.15`, mode-targeted engagement, and valence zero. Use exponential approach so results do not depend on frame rate:

```ts
function approach(current: number, target: number, rate: number, delta: number): number {
  return current + (target - current) * (1 - Math.exp(-rate * delta));
}
```

Quiet targets temperament energy and raises restlessness only in nonworking visible modes. Working/streaming targets engagement `0.85`; attention/input/approval target `0.95`; ready targets `0.35`; offline targets `0.15`. Valence approaches zero at rate `0.04`. Clamp every output and treat invalid effects as zero.

- [ ] **Step 4: Run focused test and type-check**

```bash
cd Character
npm test -- src/lifeState.test.ts
npm run typecheck
```

Expected: PASS.

- [ ] **Step 5: Commit the life-state chunk**

```bash
git add Character/src/lifeState.ts Character/src/lifeState.test.ts
git commit -m "feat: add bounded character life state"
```

---

### Task 8: Replace random gaze with attention and narrow ambient output to physiology

**Files:**
- Create: `Character/src/attentionController.ts`
- Create: `Character/src/attentionController.test.ts`
- Modify: `Character/src/ambientScheduler.ts`
- Modify: `Character/src/ambientScheduler.test.ts`
- Modify: `Character/src/characterRuntime.ts`
- Modify: `Character/src/characterRuntime.test.ts`
- Modify: `Character/src/behaviorDirector.ts`
- Modify: `Character/src/behaviorDirector.test.ts`

**Interfaces:**
- Consumes: protocol `NormalizedPointer`, snapshot mode/panel side/reduced motion.
- Produces:

```ts
export type AttentionTarget =
  | "neutral" | "user" | "panel" | "work" | "pointer" | "ambient";

export interface ResolvedAttention {
  target: AttentionTarget;
  point: NormalizedPointer | null;
  stableDuringPerform: boolean;
  blinkRequested: boolean;
}

export class AttentionController {
  observePointer(
    pointer: NormalizedPointer | null,
    nowMilliseconds: number,
    directInteraction?: boolean,
  ): void;
  resolve(input: {
    nowMilliseconds: number;
    semanticTarget: Exclude<AttentionTarget, "pointer">;
    panelSide: "left" | "right" | null;
    reducedMotion: boolean;
    stableDuringPerform: boolean;
  }): ResolvedAttention;
  reset(nowMilliseconds: number): void;
}

export interface PhysiologyFrame {
  blinkWeight: number;
  vowelWeight: number;
}
```

- [ ] **Step 1: Write failing attention and physiology-only tests**

Attention tests prove that entering the personal region, direct interaction, or a sharp movement after quiet creates pointer salience; small continuous motion does not renew dwell; semantic panel/user targets outrank pointer; dwell prevents thrash; habituation blocks immediate reacquisition; and reduced motion never selects pointer.

Ambient tests remove every `unattendedGaze` expectation and assert exact output keys:

```ts
expect(scheduler.tick()).toEqual({ blinkWeight: 0, vowelWeight: 0 });
expect("unattendedGaze" in scheduler.tick()).toBe(false);
```

- [ ] **Step 2: Run focused tests and verify failure**

```bash
cd Character
npm test -- src/attentionController.test.ts src/ambientScheduler.test.ts \
  src/characterRuntime.test.ts
```

Expected: FAIL because attention does not exist and ambient frames still select gaze.

- [ ] **Step 3: Implement attention salience, dwell, and habituation**

Use monotonic milliseconds. Pointer personal area is normalized `x: 0.2...0.8`, `y: 0.05...0.7`; sharp speed is at least `0.9` normalized units/second; dwell is 900 milliseconds; pointer habituation is 4 seconds. Semantic targets always win. A target-class change requests one blink. Reduced motion ignores pointer observations but permits slow semantic targets.

- [ ] **Step 4: Remove gaze ownership from `AmbientScheduler`**

Delete `nextGazeAt`, active gaze state, and `unattendedGaze`. Preserve exact blink phase timing, speaking vowel bounds, reset, disposal, and injected clock/random. Update runtime interfaces from `AmbientFrame` to `PhysiologyFrame` without changing frame cadence.

Make the current director accept `PhysiologyFrame`, stop reading `ambient.unattendedGaze`, and send `unattendedGaze: null` through its legacy procedural sink until Task 10 replaces that sink with resolved attention. This is a mechanical ownership change only; event-to-motion behavior remains unchanged in this task.

- [ ] **Step 5: Run focused tests and type-check**

```bash
cd Character
npm test -- src/attentionController.test.ts src/ambientScheduler.test.ts \
  src/characterRuntime.test.ts
npm run typecheck
npm run sync:embedded
npm run check:embedded
```

Expected: PASS.

- [ ] **Step 6: Commit the attention/physiology chunk**

```bash
git add Character/src/attentionController.ts \
  Character/src/attentionController.test.ts \
  Character/src/ambientScheduler.ts Character/src/ambientScheduler.test.ts \
  Character/src/characterRuntime.ts Character/src/characterRuntime.test.ts \
  Character/src/behaviorDirector.ts Character/src/behaviorDirector.test.ts \
  Character/Embedded/assets/character.js
git commit -m "feat: add selective character attention"
```

---

### Task 9: Define semantic behavior data and bounded decision traces

**Files:**
- Create: `Character/src/behaviorDefinitions.ts`
- Create: `Character/src/behaviorDefinitions.test.ts`
- Create: `Character/src/decisionTrace.ts`
- Create: `Character/src/decisionTrace.test.ts`
- Create: `Character/src/seededRandom.ts`
- Create: `Character/src/seededRandom.test.ts`

**Interfaces:**
- Consumes: Task 1 manifest, Task 7 life effects, Task 8 attention targets.
- Produces:

```ts
export type BehaviorId =
  | "quietPresence" | "acknowledge" | "requestAttention" | "greet"
  | "think" | "survey" | "selfAdjust" | "celebrate" | "recover"
  | "play" | "speakGesture";

export type BehaviorCauseKind =
  | "event" | "mode" | "interaction" | "drive" | "recovery" | "explicit";

export type DecisionRejectionReason =
  | "stale" | "cause" | "suspended" | "reducedMotion" | "unavailable"
  | "cooldown" | "energy" | "modeSuppressed" | "premise" | "motionDebt"
  | "commitment";

export type BehaviorExpression =
  | "subdued" | "searching" | "neutral" | "focused" | "surprised"
  | "sad" | "happy";

export interface BehaviorDefinition {
  id: BehaviorId;
  family: string;
  causes: readonly BehaviorCauseKind[];
  motions: readonly MotionId[];
  notice: { attention: AttentionTarget; expression: BehaviorExpression };
  settle: { attention: AttentionTarget; expression: BehaviorExpression; idleFamily: string };
  stateAffinity: Partial<Record<keyof LifeState, number>>;
  traitAffinity: Partial<Record<keyof Omit<CharacterTemperament, "seed">, number>>;
  minimumEnergy: number;
  motionDebtCost: number;
  effects: LifeEffect;
  cooldownMilliseconds: number;
  repetitionPenalty: number;
  interruption: "immediate" | "afterNotice" | "finishPerform";
  maximumAgeMilliseconds: number;
  reducedMotion: { kind: "allow" | "substitute" | "procedural"; motion?: MotionId };
}

export interface DecisionTraceEntry {
  at: number;
  cause: BehaviorCauseKind;
  mode: CharacterMode;
  stateBefore: LifeState;
  eligible: readonly { id: BehaviorId; score: number }[];
  rejected: readonly { id: BehaviorId; reason: DecisionRejectionReason }[];
  selected: BehaviorId;
  motion: MotionId | null;
  motionDebt: number;
  outcome: "selected" | "completed" | "interrupted" | "unavailable";
}

export class DecisionTrace {
  constructor(capacity?: number);
  push(entry: DecisionTraceEntry): void;
  entries(): readonly DecisionTraceEntry[];
}

export interface BehaviorRandom {
  reseed(seed: bigint): void;
  next(): number;
}

export class SeededBehaviorRandom implements BehaviorRandom {
  constructor(seed?: bigint);
  reseed(seed: bigint): void;
  next(): number;
}
```

- [ ] **Step 1: Write failing definition-validation and ring-buffer tests**

Assert exactly 11 definitions, every referenced motion exists, no quarantined motion is autonomous, premise-sensitive motion appears only in `play` and still requires explicit cause, quiet presence has no required one-shot and is always procedural-capable, every behavior has reduced-motion handling, and dances appear only in `celebrate`/`play`.

Trace tests use capacity 3, push four entries, expect only the last three immutable snapshots, and recursively assert values contain only booleans, finite numbers, allowed enums/IDs, arrays, and plain objects—never arbitrary task strings. Seeded-random tests prove identical seeds produce identical values in `[0, 1)`, reseeding resets the sequence, and distinct seeds differ.

- [ ] **Step 2: Run focused tests and verify failure**

```bash
cd Character
npm test -- src/behaviorDefinitions.test.ts src/decisionTrace.test.ts \
  src/seededRandom.test.ts
```

Expected: FAIL because both modules are missing.

- [ ] **Step 3: Add the 11 typed definitions**

Use these candidate families:

```text
quietPresence: standing_idle, v2_breathing_idle, v2_standard_idle, v2_idle, v2_happy_idle
acknowledge: nod, v2_acknowledging, v2_head_nod_yes, v2_lengthy_head_nod, v2_thoughtful_head_nod
requestAttention: v2_hand_raising, v2_reacting, v2_acknowledging
greet: v2_standing_greeting, v2_quick_formal_bow, v2_salute, v2_bashful, v2_thankful
think: v2_thinking, v2_plotting, v2_looking_down, v2_looking
survey: v2_look_around, v2_looking, v2_looking_behind
selfAdjust: v2_weight_shift, v2_neck_stretching, v2_shoulder_rubbing, v2_yawn, v2_bored
celebrate: v2_happy, v2_excited, v2_fist_pump, v2_clapping, v2_cheering, v2_victory, all dances
recover: head_shake, v2_shaking_head_no, v2_thoughtful_head_shake, v2_pouting, v2_wiping_sweat, v2_relieved_sigh
play: v2_texting, v2_listening_to_music, all dances
speakGesture: talking, v2_talking
```

Use these definition base costs and effects:

```text
quietPresence: debt 0.00; no effect
acknowledge: debt 0.02; engagement +0.05
requestAttention: debt 0.05; engagement +0.10
greet: debt 0.05; engagement +0.10, valence +0.05
think: debt 0.03; energy -0.03, engagement +0.05
survey: debt 0.05; energy -0.03, restlessness -0.20
selfAdjust: debt 0.05; energy -0.05, restlessness -0.35
celebrate: debt 0.25; energy -0.20, valence +0.25
recover: debt 0.05; energy -0.05, valence +0.15
play: debt 0.20; energy -0.25, restlessness -0.20, valence +0.10
speakGesture: debt 0.03; energy -0.03, engagement +0.03
```

The director adds `0.5 * selectedMotion.intensity` to the definition base debt and clamps the result to `0...0.75`. This makes a dance cost exactly `0.75` and keeps subtle gestures materially cheaper. Recovery is eligible only under negative valence or a failure/interruption cause, so its positive valence effect moves the character toward neutral rather than creating an unrelated positive mood.

Use these cooldowns and maximum ages:

```text
quietPresence: cooldown 0, age 15000
acknowledge: cooldown 5000, age 8000
requestAttention: cooldown 8000, age 15000
greet: cooldown 600000, age 15000
think: cooldown 30000, age 15000
survey: cooldown 45000, age 15000
selfAdjust: cooldown 60000, age 15000
celebrate: cooldown 30000, age 10000
recover: cooldown 10000, age 12000
play: cooldown 60000, age 30000
speakGesture: cooldown 8000, age 5000
```

Affinity weights are finite values in `-1...1` and use this exact sparse table:

```text
quietPresence: state {}, traits {}
acknowledge: state {engagement: 0.6}, traits {sociability: 0.4}
requestAttention: state {engagement: 0.8}, traits {expressiveness: 0.2}
greet: state {engagement: 0.4}, traits {sociability: 0.8}
think: state {engagement: 0.8}, traits {curiosity: 0.4}
survey: state {restlessness: 0.8}, traits {curiosity: 0.8}
selfAdjust: state {restlessness: 1.0}, traits {vitality: 0.2}
celebrate: state {energy: 0.8, valence: 0.6}, traits {expressiveness: 0.8}
recover: state {valence: -1.0}, traits {vitality: 0.2}
play: state {energy: 0.7, restlessness: 0.4}, traits {curiosity: 0.6, expressiveness: 0.7}
speakGesture: state {engagement: 0.7}, traits {sociability: 0.4}
```

Quiet gains its context score inside the arbiter.

- [ ] **Step 4: Implement the bounded trace**

Default capacity is 64 and valid range is `1...256`. Clone entries on insertion and return frozen copies. Reject nonfinite numbers and strings outside `DecisionRejectionReason`. Do not export serialization or persistence APIs.

Implement `SeededBehaviorRandom` with a masked nonzero 64-bit xorshift state. Convert the low 53 bits to `Number / 2 ** 53`; never use wall-clock data, `Math.random()`, or persisted generator state. A zero seed maps to one fixed nonzero constant.

- [ ] **Step 5: Run focused tests and type-check**

```bash
cd Character
npm test -- src/behaviorDefinitions.test.ts src/decisionTrace.test.ts \
  src/seededRandom.test.ts
npm run typecheck
```

Expected: PASS.

- [ ] **Step 6: Commit the behavior-data chunk**

```bash
git add Character/src/behaviorDefinitions.ts \
  Character/src/behaviorDefinitions.test.ts \
  Character/src/decisionTrace.ts Character/src/decisionTrace.test.ts \
  Character/src/seededRandom.ts Character/src/seededRandom.test.ts
git commit -m "feat: define embodied character behaviors"
```

---

### Task 10: Replace direct clip mapping with notice-perform-settle arbitration

**Files:**
- Rewrite: `Character/src/behaviorDirector.ts`
- Rewrite: `Character/src/behaviorDirector.test.ts`
- Modify: `Character/src/vrmBehaviorApplicator.ts`
- Modify: `Character/src/vrmBehaviorApplicator.test.ts`
- Modify: `Character/src/productionCharacterRuntime.ts`
- Modify: `Character/src/characterBehaviorIntegration.test.ts`

**Interfaces:**
- Consumes: Tasks 7–9 pure modules and Task 4 async playback.
- Produces:

```ts
export interface BehaviorClock { nowMilliseconds(): number; }

export interface BehaviorDirectorOptions {
  clock: BehaviorClock;
  random: BehaviorRandom;
  definitions?: readonly BehaviorDefinition[];
  isMotionAvailable(id: MotionId): boolean;
  trace?: DecisionTrace;
}

export interface BehaviorPresentation {
  motion: MotionId;
  expression: BehaviorExpression;
  expressionWeight: number;
  attention: ResolvedAttention;
  speaking: boolean;
}

export interface BehaviorSink {
  applyPresentation(presentation: BehaviorPresentation): void;
  applyPhysiology(frame: PhysiologyFrame, attention: ResolvedAttention): void;
  playFullBody(
    request: { motion: MotionId; generation: number },
    completion: (result: "finished" | "unavailable") => void,
  ): void;
  cancelFullBody(generation: number): void;
}
```

- [ ] **Step 1: Write the failing state-machine and arbitration tests**

Required cases:

- A request event emits notice presentation, waits its notice deadline, starts one body motion, then emits settle presentation and applies effects once.
- A critical failure interrupts any ambient/normal generation immediately; an ordinary act marked `finishPerform` does not.
- Only one highest-priority pending event exists; equivalent requests coalesce; expired completion events never start body motion.
- Quiet is eligible in every visible noncritical state and wins under working/streaming suppression or high motion debt.
- Same seed and input sequence select the same variants; random choice is limited to the top three candidates within the configured score band. `setSnapshot()` reseeds only when the temperament seed changes, never on ordinary snapshot revision changes.
- Family cooldown and debt prevent storms; semantic critical fallback may use the only available compatible motion.
- Reduced-motion change cancels incompatible performance and settles through a subtle/procedural substitute.
- An unavailable selected motion is traced, re-scored once, and falls back to another variant or quiet without recursion.
- `dancing: true` authorizes one dance act at a time; completion settles and reconsiders; no action is configured to repeat-loop.

- [ ] **Step 2: Run focused tests and verify failure**

```bash
cd Character
npm test -- src/behaviorDirector.test.ts src/vrmBehaviorApplicator.test.ts \
  src/characterBehaviorIntegration.test.ts
```

Expected: FAIL against the six-motion direct mapping.

- [ ] **Step 3: Implement constant-space causes and candidate scoring**

Store one active act, one pending semantic event, latest event sequence, family-last-used map bounded by the finite definition set, state, debt, and the next ambient opportunity. Event maximum ages come from definitions; ambient reconsideration is scheduled between 7 and 15 seconds using `random.next()` and never directly selects an action.

Map causes to candidates without direct clip mappings:

```text
offline/connecting -> ready: greet, acknowledge, quietPresence
working mode: think, speakGesture when streaming, quietPresence
needsApproval/needsInput/needsAttention or requestArrived: requestAttention, acknowledge
turnCompleted external/standard: acknowledge; eligible celebration completion: acknowledge, celebrate
turnInterrupted/turnFailed: recover
explicitCelebration or persistent dancing: celebrate, play
salient pointer interaction: acknowledge, quietPresence
high restlessness drive: survey, selfAdjust, quietPresence
low energy drive: selfAdjust using yawn/relief candidates, quietPresence
all other visible modes: quietPresence
```

Score only eligible definitions:

```ts
score = causeStrength
  + semanticFit
  + lifeStateFit
  + temperamentFit
  + novelty
  - repetitionPenalty
  - motionDebt
  - transitionCost;
```

Use exact component scales:

- Cause strength: critical event `4`, attention event `3`, normal/explicit event `2.5`, mode transition `1.5`, interaction `1.5`, recovery `1.5`, and drive pressure `clamp(pressure, 0, 1) * 2`.
- Semantic fit: matching mode family `+1`; autonomous body motion while working/streaming `-3`; `speakGesture` while streaming `+1`; quiet while working/streaming `+1`.
- State and temperament fit: sum each definition affinity weight multiplied by its current normalized value, divided by the number of declared affinities.
- Novelty: `+0.25` before a positive-cooldown family is used; afterward `+0.25 * clamp(age / cooldown, 0, 1)`. A zero-cooldown family receives zero novelty.
- Repetition: hard-reject inside a positive cooldown; afterward subtract `repetitionPenalty * exp(-age / cooldown)`. A zero-cooldown family receives zero repetition penalty.
- Motion debt: subtract `definition.motionDebtCost * motionDebt * 2`.
- Transition cost: subtract `0.25 * abs(currentIntensity - candidateIntensity)` and another `0.25` when entering or leaving an expansive transition class.

Critical event candidates outrank autonomous candidates before numeric scoring. Working or streaming applies a strong negative autonomous semantic fit. Clamp debt `0...1`; decay it only during quiet time. Choose among at most the top three candidates within a fixed 0.15 score band using injected random.

- [ ] **Step 4: Implement the three phases and async unavailable fallback**

`notice` changes attention/expression for 120–350 milliseconds according to cause importance. `perform` asks the sink to play exactly one full-body motion. `settle` applies effects once, records cooldown/debt, chooses a contextual idle from enabled repeatable idle candidates, and holds afterglow for 500–3000 milliseconds before the act is fully released.

Completion and async load callbacks must check the act generation. Unavailable result records trace outcome, removes that variant from the current decision, and re-scores once. Ambient candidates are dropped rather than queued.

Within the selected definition, rank motion variants by availability, premise, reduced-motion policy, family recency, and distance between manifest intensity and `energy * expressiveness`; choose from the top three within the same 0.15 band. `explicitCelebration(arms|snake)` prefers its requested legacy dance. Persistent `dancing: true` rotates all seven dance variants without immediate repeat.

- [ ] **Step 5: Make the applicator a nonselecting playback adapter**

Remove `persistentMotionFor()` and every semantic motion choice. `applyPresentation()` forwards the already-selected persistent idle, expression, and attention. `playFullBody()` calls async `controller.requestMotion()`; `started` waits for the controller completion callback, while `unavailable` completes with that result and `superseded` does nothing for an obsolete generation. Gaze coordinates remain implemented in `VrmBehaviorApplicator`, but target choice comes from `AttentionController`.

- [ ] **Step 6: Compose production dependencies**

`productionCharacterRuntime.ts` creates the clock, `SeededBehaviorRandom`, `AttentionController`, definitions, optional development trace, director, applicator, and existing animation controller. The director reseeds the generator from the first snapshot temperament and only when that persisted seed changes. Preserve renderer/context-loss lifecycle and native reaction-completion messages.

- [ ] **Step 7: Run focused tests and type-check**

```bash
cd Character
npm test -- src/behaviorDirector.test.ts src/vrmBehaviorApplicator.test.ts \
  src/characterBehaviorIntegration.test.ts src/productionCatalog.test.ts
npm run typecheck
npm run sync:embedded
npm run check:embedded
```

Expected: PASS.

- [ ] **Step 8: Commit the embodied director chunk**

```bash
git add Character/src/behaviorDirector.ts Character/src/behaviorDirector.test.ts \
  Character/src/vrmBehaviorApplicator.ts \
  Character/src/vrmBehaviorApplicator.test.ts \
  Character/src/productionCharacterRuntime.ts \
  Character/src/characterBehaviorIntegration.test.ts \
  Character/Embedded/assets/character.js
git commit -m "feat: orchestrate causal character behavior"
```

---

### Task 11: Add suspension continuity, simulations, audition diagnostics, and final artifacts

**Files:**
- Modify: `Character/src/adaptiveFrameLoop.ts`
- Modify: `Character/src/adaptiveFrameLoop.test.ts`
- Modify: `Character/src/characterRuntime.ts`
- Modify: `Character/src/characterRuntime.test.ts`
- Create: `Character/src/behaviorSimulation.test.ts`
- Modify: `Character/src/main.ts`
- Modify: `Character/src/styles.css`
- Modify: `Character/README.md`
- Regenerate: `Character/Embedded/assets/character.js`

**Interfaces:**
- Consumes: integrated director and manifest-driven controller.
- Produces lifecycle methods:

```ts
BehaviorDirector.suspend(nowMilliseconds: number): void;
BehaviorDirector.resume(nowMilliseconds: number): void;
BehaviorDirector.readDebugState(): Readonly<{
  lifeState: LifeState;
  motionDebt: number;
  activeBehavior: BehaviorId | null;
  lastDecision: DecisionTraceEntry | null;
}>;
```

- [ ] **Step 1: Write failing suspension and simulation tests**

Add `onSuspend` to frame-loop test harness and prove exactly one suspend/resume transition, zero first-resume frame delta, no ambient act during suspension, analytical transient decay on resume, and no unseen event creation.

Create compressed simulations with fake clock and fixed seeds for quiet ready, sustained working/streaming, repeated success, long success, repeated failure, persistent attention request, pointer pressure, explicit dance, suspension, avatar replacement, optional asset failure, and reduced motion.

Acceptance assertions:

```ts
expect(neutral.quietRatio).toBeGreaterThanOrEqual(0.80);
expect(working.quietRatio).toBeGreaterThanOrEqual(0.95);
expect(simulation.autonomousHighIntensityActs).toBe(0);
expect(simulation.expiredBodyActs).toBe(0);
expect(simulation.stateSamples.every(isBoundedLifeState)).toBe(true);
expect(reduced.selectedMotions.every(isReducedMotionSafe)).toBe(true);
```

- [ ] **Step 2: Run focused tests and verify failure**

```bash
cd Character
npm test -- src/adaptiveFrameLoop.test.ts src/characterRuntime.test.ts \
  src/behaviorSimulation.test.ts
```

Expected: FAIL because suspend/resume integration and simulations do not exist.

- [ ] **Step 3: Implement analytical suspension continuity**

`AdaptiveFrameLoop` emits transition callbacks once. Runtime forwards them to physiology reset and director suspend/resume. Resume advances only slow state decay through a clamped analytical duration, clears pointer attention/habituation safely, and schedules a new ambient opportunity; it never passes hidden elapsed time as one frame delta.

Use `hasActiveBehavior` rather than reaction-only state for active cadence.

- [ ] **Step 4: Make development audition and trace display manifest-driven**

Build all buttons from `MOTIONS`, show role/preload/availability/premise labels, and allow explicit audition of quarantined motions only on the development page. Await `requestMotion()` and display `unavailable` rather than setting a false active state. Add a compact current life-state, debt, active behavior, and last-decision view; do not add it to production HTML.

Document curation workflow in `Character/README.md`: audition each enabled motion on female and male for framing, root drift, loop seam, fade, gaze/expression compatibility, and premise coherence; correct manifest metadata rather than controller branches.

- [ ] **Step 5: Run all Character checks and regenerate embedded output**

```bash
cd Character
npm test
npm run typecheck
npm run build
npm run check:production
npm run sync:embedded
npm run check:embedded
```

Expected: all commands exit 0 and `Embedded/assets/character.js` changes only as generated production output.

- [ ] **Step 6: Run full native tests and debug/release builds**

```bash
cd ..
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet \
  -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO
xcodebuild -project DesktopPet.xcodeproj -scheme DesktopPet \
  -configuration Debug CODE_SIGNING_ALLOWED=NO \
  -derivedDataPath /tmp/desktop-pet-embodied-debug build
xcodebuild -project DesktopPet.xcodeproj -scheme DesktopPet \
  -configuration Release CODE_SIGNING_ALLOWED=NO \
  -derivedDataPath /tmp/desktop-pet-embodied-release build
git diff --check
```

Expected: tests and both builds exit 0; no whitespace errors.

- [ ] **Step 7: Commit diagnostics, simulations, docs, and generated output**

```bash
git add Character/src/adaptiveFrameLoop.ts \
  Character/src/adaptiveFrameLoop.test.ts Character/src/characterRuntime.ts \
  Character/src/characterRuntime.test.ts \
  Character/src/behaviorSimulation.test.ts Character/src/main.ts \
  Character/src/styles.css Character/README.md \
  Character/Embedded/assets/character.js
git commit -m "test: verify embodied character behavior"
```

---

## Final Verification and Review

After Task 11:

- Run `git status --short`; it must be empty.
- Run `cd Character && npm run check` from a clean tree.
- Run the full Xcode test command once more.
- Generate one whole-branch review package from commit `25d4528` through `HEAD`.
- Dispatch the final reviewer with the approved design, this plan, review package, test evidence, and accumulated minor-finding ledger.
- Fix every Critical or Important finding in one final fix chunk, rerun covering tests, commit, and re-review.
- Invoke `superpowers:finishing-a-development-branch` only after the final review is clean.
