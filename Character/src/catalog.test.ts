import { describe, expect, it } from "vitest";

import {
  AVATARS,
  LOOPING_MOTION_IDS,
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

  it("declares idle and talking as distinct authored loops", () => {
    expect(MOTIONS).toEqual([
      {
        id: "standing_idle",
        label: "Standing Idle",
        path: "motions/standing_idle.vrma",
        role: "idleLoop",
        seam: {
          maximumPositionDelta: 0.02,
          maximumRotationRadians: 0.1,
        },
      },
      {
        id: "arms_hip_hop_dance",
        label: "Arms Hip Hop Dance",
        path: "motions/arms_hip_hop_dance.vrma",
        role: "reaction",
      },
      {
        id: "snake_hip_hop_dance",
        label: "Snake Hip Hop Dance",
        path: "motions/snake_hip_hop_dance.vrma",
        role: "reaction",
      },
      {
        id: "talking",
        label: "Talking",
        path: "motions/talking.vrma",
        role: "talkingLoop",
        seam: {
          maximumPositionDelta: 0.02,
          maximumRotationRadians: 0.1,
        },
      },
      {
        id: "thoughtful_head_nod",
        label: "Thoughtful Head Nod",
        path: "motions/thoughtful_head_nod.vrma",
        role: "reaction",
      },
      {
        id: "thoughtful_head_shake",
        label: "Thoughtful Head Shake",
        path: "motions/thoughtful_head_shake.vrma",
        role: "reaction",
      },
    ]);

    expect(PERSISTENT_MOTION_ID).toBe("standing_idle");
    expect(LOOPING_MOTION_IDS).toEqual(["standing_idle", "talking"]);
    expect(ONE_SHOT_MOTION_IDS).toEqual([
      "arms_hip_hop_dance",
      "snake_hip_hop_dance",
      "thoughtful_head_nod",
      "thoughtful_head_shake",
    ]);
  });
});
