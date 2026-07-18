import { describe, expect, it } from "vitest";

import {
  AVATARS,
  MOTIONS,
  ONE_SHOT_MOTION_IDS,
  PERSISTENT_MOTION_ID,
  persistentMotionFor,
} from "./catalog";

describe("production character catalog", () => {
  it("declares the complete production motion catalog", () => {
    expect(AVATARS.map(({ id, path }) => ({ id, path }))).toEqual([
      { id: "female", path: "models/female.vrm" },
      { id: "male", path: "models/male.vrm" },
    ]);
    expect(MOTIONS).toHaveLength(52);
    expect(ONE_SHOT_MOTION_IDS).toHaveLength(47);
    expect(PERSISTENT_MOTION_ID).toBe("standing_idle");
  });

  it("returns the default idle for non-idle motions", () => {
    expect(persistentMotionFor("talking")).toBe("standing_idle");
    expect(persistentMotionFor("standing_idle")).toBe("standing_idle");
  });
});
