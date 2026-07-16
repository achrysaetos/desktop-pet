# Replace Character Motions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Replace the Character harness's seven old VRMA motions with the six newly supplied motions, using Standing Idle as the persistent default.

**Architecture:** Keep the existing catalog-driven UI, asset repository, and animation controller unchanged in structure. Replace the catalog's typed motion definitions, migrate behavioral tests to the new IDs, normalize the new asset filenames, remove obsolete assets, and update the README's observable expectations.

**Tech Stack:** TypeScript 6, Vite 8, Vitest 4, VRMA 1.0 assets

## Global Constraints

- Expose exactly six motions.
- Use `standing_idle` as the initial, persistent, and one-shot fallback motion.
- Treat the other five motions as one-shots.
- Use snake-case filenames under `Character/public/motions/`.
- Remove all seven obsolete VRMA files and leave no compatibility aliases.
- Preserve the existing catalog-driven UI and crossfade behavior.

---

### Task 1: Replace the typed motion catalog and behavioral references

**Files:**
- Modify: `Character/src/catalog.test.ts`
- Modify: `Character/src/catalog.ts`
- Modify: `Character/src/animationController.test.ts`
- Modify: `Character/src/assetRepository.test.ts`
- Modify: `Character/src/threeVrmPlayback.test.ts`

**Interfaces:**
- Consumes: the existing `MOTIONS`, `MotionId`, `PERSISTENT_MOTION_ID`, and `ONE_SHOT_MOTION_IDS` exports from `Character/src/catalog.ts`
- Produces: the same exports with `MotionId` equal to `"standing_idle" | "arms_hip_hop_dance" | "snake_hip_hop_dance" | "talking" | "thoughtful_head_nod" | "thoughtful_head_shake"`

- [ ] **Step 1: Write the failing catalog expectation**

Replace the motion test in `Character/src/catalog.test.ts` with an exact six-entry expectation:

```ts
it("contains all six supplied motions with Standing Idle persistent", () => {
  expect(MOTIONS).toEqual([
    {
      id: "standing_idle",
      label: "Standing Idle",
      path: "motions/standing_idle.vrma",
      role: "persistent",
    },
    {
      id: "arms_hip_hop_dance",
      label: "Arms Hip Hop Dance",
      path: "motions/arms_hip_hop_dance.vrma",
      role: "oneShot",
    },
    {
      id: "snake_hip_hop_dance",
      label: "Snake Hip Hop Dance",
      path: "motions/snake_hip_hop_dance.vrma",
      role: "oneShot",
    },
    {
      id: "talking",
      label: "Talking",
      path: "motions/talking.vrma",
      role: "oneShot",
    },
    {
      id: "thoughtful_head_nod",
      label: "Thoughtful Head Nod",
      path: "motions/thoughtful_head_nod.vrma",
      role: "oneShot",
    },
    {
      id: "thoughtful_head_shake",
      label: "Thoughtful Head Shake",
      path: "motions/thoughtful_head_shake.vrma",
      role: "oneShot",
    },
  ]);

  expect(PERSISTENT_MOTION_ID).toBe("standing_idle");
  expect(ONE_SHOT_MOTION_IDS).toEqual([
    "arms_hip_hop_dance",
    "snake_hip_hop_dance",
    "talking",
    "thoughtful_head_nod",
    "thoughtful_head_shake",
  ]);
});
```

- [ ] **Step 2: Run the focused test and verify RED**

Run: `npm test -- src/catalog.test.ts` from `Character/`

Expected: FAIL because the catalog still contains seven old motion definitions and `PERSISTENT_MOTION_ID` is still `model_pose`.

- [ ] **Step 3: Implement the six-entry catalog**

Replace `MOTIONS`, `PERSISTENT_MOTION_ID`, and `ONE_SHOT_MOTION_IDS` in `Character/src/catalog.ts` with:

```ts
export const MOTIONS = [
  {
    id: "standing_idle",
    label: "Standing Idle",
    path: "motions/standing_idle.vrma",
    role: "persistent",
  },
  {
    id: "arms_hip_hop_dance",
    label: "Arms Hip Hop Dance",
    path: "motions/arms_hip_hop_dance.vrma",
    role: "oneShot",
  },
  {
    id: "snake_hip_hop_dance",
    label: "Snake Hip Hop Dance",
    path: "motions/snake_hip_hop_dance.vrma",
    role: "oneShot",
  },
  {
    id: "talking",
    label: "Talking",
    path: "motions/talking.vrma",
    role: "oneShot",
  },
  {
    id: "thoughtful_head_nod",
    label: "Thoughtful Head Nod",
    path: "motions/thoughtful_head_nod.vrma",
    role: "oneShot",
  },
  {
    id: "thoughtful_head_shake",
    label: "Thoughtful Head Shake",
    path: "motions/thoughtful_head_shake.vrma",
    role: "oneShot",
  },
] as const;

export const PERSISTENT_MOTION_ID = "standing_idle" as const;
export const ONE_SHOT_MOTION_IDS = [
  "arms_hip_hop_dance",
  "snake_hip_hop_dance",
  "talking",
  "thoughtful_head_nod",
  "thoughtful_head_shake",
] as const satisfies readonly MotionId[];
```

- [ ] **Step 4: Migrate test fixtures to valid new IDs and paths**

In `Character/src/animationController.test.ts`, make these mechanical substitutions so the same controller behaviors are tested:

```text
model_pose -> standing_idle
greeting -> arms_hip_hop_dance
spin -> snake_hip_hop_dance
```

Also update catalog-size assertions from `7` to `6`, two-avatar clip assertions from `14` to `12`, and use `talking` instead of `peace_sign` as the intermediate queued motion.

In `Character/src/assetRepository.test.ts`, replace `model_pose.vrma` with `standing_idle.vrma`, change the successful retry size from `7` to `6`, and change the two loading attempts from `14` calls to `12`.

In `Character/src/threeVrmPlayback.test.ts`, replace the illustrative `model_pose` clip name with `standing_idle`.

- [ ] **Step 5: Run all TypeScript tests and verify GREEN**

Run: `npm test` from `Character/`

Expected: all Vitest suites pass with zero failures.

- [ ] **Step 6: Commit the typed catalog change**

```bash
git add Character/src/catalog.ts Character/src/catalog.test.ts Character/src/animationController.test.ts Character/src/assetRepository.test.ts Character/src/threeVrmPlayback.test.ts
git commit -m "feat: replace character motion catalog"
```

### Task 2: Replace the VRMA assets and documentation

**Files:**
- Rename: `Character/public/motions/Standing Idle.vrma` to `Character/public/motions/standing_idle.vrma`
- Rename: `Character/public/motions/Arms Hip Hop Dance.vrma` to `Character/public/motions/arms_hip_hop_dance.vrma`
- Rename: `Character/public/motions/Snake Hip Hop Dance.vrma` to `Character/public/motions/snake_hip_hop_dance.vrma`
- Rename: `Character/public/motions/Talking.vrma` to `Character/public/motions/talking.vrma`
- Rename: `Character/public/motions/Thoughtful Head Nod.vrma` to `Character/public/motions/thoughtful_head_nod.vrma`
- Rename: `Character/public/motions/Thoughtful Head Shake.vrma` to `Character/public/motions/thoughtful_head_shake.vrma`
- Delete: `Character/public/motions/model_pose.vrma`
- Delete: `Character/public/motions/full_body.vrma`
- Delete: `Character/public/motions/greeting.vrma`
- Delete: `Character/public/motions/peace_sign.vrma`
- Delete: `Character/public/motions/shoot.vrma`
- Delete: `Character/public/motions/spin.vrma`
- Delete: `Character/public/motions/squat.vrma`
- Modify: `Character/README.md`

**Interfaces:**
- Consumes: the six asset paths defined by `MOTIONS`
- Produces: exactly six readable glTF binary VRMA files at those paths, plus documentation matching runtime behavior

- [ ] **Step 1: Normalize the new assets and remove the old assets**

Rename the six supplied files to their snake-case catalog paths, preserving their binary contents. Delete only the seven obsolete files listed above.

- [ ] **Step 2: Update the README's runtime contract**

Change the run description to:

```text
The page starts with the female avatar playing `standing_idle`. The other five
buttons are one-shots and return to Standing Idle when finished.
```

Update manual smoke-test step 3 to say every one-shot returns to Standing Idle, and step 5 to expect each of the six VRMA files to be fetched once.

- [ ] **Step 3: Verify the asset directory exactly matches the catalog**

Run from the repository root:

```bash
find Character/public/motions -maxdepth 1 -type f -name '*.vrma' -print | sort
file Character/public/motions/*.vrma
```

Expected: exactly the six snake-case paths from `MOTIONS`; every file is reported as a glTF binary model, version 2.

- [ ] **Step 4: Run the full project verification**

Run: `npm run check` from `Character/`

Expected: all Vitest suites pass, TypeScript reports no errors, and Vite exits successfully after producing `dist/`.

- [ ] **Step 5: Confirm no obsolete source or asset reference remains**

Run from the repository root:

```bash
rg -n 'model_pose|full_body|greeting|peace_sign|shoot|spin|squat' Character
```

Expected: no matches.

- [ ] **Step 6: Commit the completed replacement**

```bash
git add Character/public/motions Character/README.md
git commit -m "feat: install new character motions"
```
