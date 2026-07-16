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

  it("contains all seven supplied motions with one persistent pose", () => {
    expect(MOTIONS).toEqual([
      {
        id: "model_pose",
        label: "Model pose",
        path: "motions/model_pose.vrma",
        role: "persistent",
      },
      {
        id: "full_body",
        label: "Full body",
        path: "motions/full_body.vrma",
        role: "oneShot",
      },
      {
        id: "greeting",
        label: "Greeting",
        path: "motions/greeting.vrma",
        role: "oneShot",
      },
      {
        id: "peace_sign",
        label: "Peace sign",
        path: "motions/peace_sign.vrma",
        role: "oneShot",
      },
      {
        id: "shoot",
        label: "Shoot",
        path: "motions/shoot.vrma",
        role: "oneShot",
      },
      {
        id: "spin",
        label: "Spin",
        path: "motions/spin.vrma",
        role: "oneShot",
      },
      {
        id: "squat",
        label: "Squat",
        path: "motions/squat.vrma",
        role: "oneShot",
      },
    ]);

    expect(PERSISTENT_MOTION_ID).toBe("model_pose");
    expect(ONE_SHOT_MOTION_IDS).toEqual([
      "full_body",
      "greeting",
      "peace_sign",
      "shoot",
      "spin",
      "squat",
    ]);
  });
});
