import { describe, expect, it } from "vitest";

import {
  AVATARS,
  MOTIONS,
  ONE_SHOT_MOTION_IDS,
  PERSISTENT_MOTION_ID,
} from "./catalog";

describe("asset catalog", () => {
  it("contains exactly the two supplied avatars", () => {
    expect(AVATARS).toEqual([
      { id: "female", label: "Female", path: "models/female.vrm" },
      { id: "male", label: "Male", path: "models/male.vrm" },
    ]);
  });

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
});
