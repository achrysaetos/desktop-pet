import { describe, expect, it } from "vitest";

import {
  AVATARS,
  MOTIONS,
  ONE_SHOT_MOTION_IDS,
  PERSISTENT_MOTION_ID,
  PRODUCTION_MOTIONS,
  motionDefinition,
} from "./catalog";
import {
  AUDITION_ONLY_MOTIONS,
  DEVELOPMENT_MOTIONS,
} from "./developmentMotionCatalog.generated";
import { QUARANTINED_MOTIONS } from "./quarantinedMotionCatalog.generated";

describe("generated asset catalog", () => {
  it("contains exactly the two supplied avatars", () => {
    expect(AVATARS).toEqual([
      { id: "female", label: "Female", path: "models/female.vrm" },
      { id: "male", label: "Male", path: "models/male.vrm" },
    ]);
  });

  it("exposes only the seven primary motions to production", () => {
    expect(PRODUCTION_MOTIONS.map(({ id, path, role, loop }) => ({
      id,
      path,
      role,
      loop,
    }))).toEqual([
      { id: "breathing_idle", path: "motions-v2/Breathing Idle.vrma", role: "idle", loop: "repeat" },
      { id: "acknowledging", path: "motions-v2/Acknowledging.vrma", role: "gesture", loop: "once" },
      { id: "fist_pump", path: "motions-v2/Fist Pump.vrma", role: "gesture", loop: "once" },
      { id: "hand_raising", path: "motions-v2/Hand Raising.vrma", role: "gesture", loop: "once" },
      { id: "thinking", path: "motions-v2/Thinking.vrma", role: "gesture", loop: "once" },
      { id: "thoughtful_head_shake", path: "motions-v2/Thoughtful Head Shake.vrma", role: "gesture", loop: "once" },
      { id: "weight_shift", path: "motions-v2/Weight Shift.vrma", role: "gesture", loop: "once" },
    ]);
    expect(MOTIONS).toBe(PRODUCTION_MOTIONS);
    expect(PERSISTENT_MOTION_ID).toBe("breathing_idle");
    expect(ONE_SHOT_MOTION_IDS).toEqual([
      "acknowledging",
      "fist_pump",
      "hand_raising",
      "thinking",
      "thoughtful_head_shake",
      "weight_shift",
    ]);
  });

  it("keeps development audition separate and makes quarantine inaccessible", () => {
    expect(AUDITION_ONLY_MOTIONS).toHaveLength(38);
    expect(QUARANTINED_MOTIONS).toHaveLength(7);
    expect(DEVELOPMENT_MOTIONS).toHaveLength(45);
    expect(DEVELOPMENT_MOTIONS.some(({ availability }) =>
      String(availability) === "quarantined"
    )).toBe(false);
    expect(DEVELOPMENT_MOTIONS.some(({ id }) =>
      String(id) === "legacy_arms_hip_hop_dance"
    )).toBe(false);
  });

  it("looks up motions only inside the injected catalog", () => {
    expect(motionDefinition(PRODUCTION_MOTIONS, "acknowledging")?.path).toBe(
      "motions-v2/Acknowledging.vrma",
    );
    expect(motionDefinition(PRODUCTION_MOTIONS, "dance_a")).toBeUndefined();
  });
});
