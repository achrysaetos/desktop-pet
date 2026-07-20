import { describe, expect, it } from "vitest";

import {
  AVATARS,
  MOTIONS,
  ONE_SHOT_MOTION_IDS,
  PERSISTENT_MOTION_ID,
  QUARANTINED_MOTIONS,
  persistentMotionFor,
} from "./catalog";

describe("asset catalog", () => {
  it("contains exactly the two supplied avatars", () => {
    expect(AVATARS).toEqual([
      { id: "female", label: "Female", path: "models/female.vrm" },
      { id: "male", label: "Male", path: "models/male.vrm" },
    ]);
  });

  it("contains the production and quarantined motion inventory", () => {
    expect(AVATARS.map(({ id }) => id)).toEqual(["female", "male"]);
    expect(MOTIONS).toHaveLength(28);
    expect(MOTIONS[0]).toEqual({
      id: "standing_idle",
      label: "Standard Idle",
      path: "motions-v2/Standard Idle.vrma",
      role: "persistent",
      loop: "repeat",
    });
    expect(QUARANTINED_MOTIONS.map(({ id }) => id)).toEqual([
      "hand_raising",
      "victory",
      "snake_dance",
      "idle_transition",
    ]);
    expect(PERSISTENT_MOTION_ID).toBe("standing_idle");
    expect(ONE_SHOT_MOTION_IDS).toHaveLength(27);
    expect(persistentMotionFor("talking")).toBe("standing_idle");
  });
});
