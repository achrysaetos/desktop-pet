import { describe, expect, it } from "vitest";

import {
  AVATARS,
  MOTIONS,
  ONE_SHOT_MOTION_IDS,
  persistentMotionFor,
} from "./catalog";

describe("production character catalog", () => {
  it("declares exactly two avatars and six semantic motions", () => {
    expect(AVATARS.map(({ id, path }) => ({ id, path }))).toEqual([
      { id: "female", path: "models/female.vrm" },
      { id: "male", path: "models/male.vrm" },
    ]);
    expect(MOTIONS).toEqual([
      {
        id: "standing_idle",
        label: "Standing Idle",
        path: "motions/standing_idle.vrma",
        role: "persistent",
        persistentSuitable: true,
      },
      {
        id: "talking",
        label: "Talking",
        path: "motions/talking.vrma",
        role: "oneShot",
        persistentSuitable: false,
      },
      {
        id: "nod",
        label: "Thoughtful Head Nod",
        path: "motions/thoughtful_head_nod.vrma",
        role: "oneShot",
        persistentSuitable: false,
      },
      {
        id: "head_shake",
        label: "Thoughtful Head Shake",
        path: "motions/thoughtful_head_shake.vrma",
        role: "oneShot",
        persistentSuitable: false,
      },
      {
        id: "arms_dance",
        label: "Arms Hip Hop Dance",
        path: "motions/arms_hip_hop_dance.vrma",
        role: "oneShot",
        persistentSuitable: false,
      },
      {
        id: "snake_dance",
        label: "Snake Hip Hop Dance",
        path: "motions/snake_hip_hop_dance.vrma",
        role: "oneShot",
        persistentSuitable: false,
      },
    ]);
    expect(ONE_SHOT_MOTION_IDS).toEqual([
      "talking",
      "nod",
      "head_shake",
      "arms_dance",
      "snake_dance",
    ]);
  });

  it("uses talking persistently only when its catalog suitability allows it", () => {
    expect(MOTIONS.find(({ id }) => id === "talking")?.persistentSuitable).toBe(false);
    expect(persistentMotionFor("talking")).toBe("standing_idle");
    expect(persistentMotionFor("standing_idle")).toBe("standing_idle");
  });
});
