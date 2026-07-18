import { describe, expect, it } from "vitest";

import {
  AVATARS,
  DEFAULT_IDLE_MOTION_ID,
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

  it("derives legacy motion selections from the complete manifest", () => {
    expect(MOTIONS).toHaveLength(52);
    expect(PERSISTENT_MOTION_ID).toBe("standing_idle");
    expect(DEFAULT_IDLE_MOTION_ID).toBe(PERSISTENT_MOTION_ID);
    expect(ONE_SHOT_MOTION_IDS).toEqual(
      MOTIONS.filter(({ loop }) => loop === "once").map(({ id }) => id),
    );
  });
});
