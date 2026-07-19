import {
  AnimationClip,
  NumberKeyframeTrack,
  QuaternionKeyframeTrack,
  VectorKeyframeTrack,
} from "three";
import { VRMAnimation } from "@pixiv/three-vrm-animation";
import { describe, expect, it } from "vitest";

import {
  MAX_IN_PLACE_ROOT_DISPLACEMENT,
  MAX_REPEAT_ROTATION_SEAM_RADIANS,
  MAX_REPEAT_VECTOR_SEAM,
  validateMotionAnimation,
  validateMotionPhysicalPolicy,
  validateRetargetedMotionClip,
} from "./motion-asset-validation.mjs";

describe("motion asset physical validation", () => {
  it("accepts one finite nonempty animation and compatible avatar clips", () => {
    const motion = definition();
    const parsed = animation();

    expect(validateMotionAnimation(motion, [parsed])).toBe(parsed);
    expect(() => validateMotionPhysicalPolicy(motion, parsed)).not.toThrow();
    expect(() => validateRetargetedMotionClip(
      motion,
      "female",
      new AnimationClip("test_motion", 1, [
        new NumberKeyframeTrack(".weight", [0, 1], [0, 1]),
      ]),
    )).not.toThrow();
  });

  it("rejects missing, duplicate, empty, nonfinite, and invalid-duration animations", () => {
    const motion = definition();
    expect(() => validateMotionAnimation(motion, [])).toThrow("exactly one");
    expect(() => validateMotionAnimation(motion, [animation(), animation()])).toThrow(
      "exactly one",
    );
    expect(() => validateMotionAnimation(motion, [animation({ includeTracks: false })])).toThrow(
      "nonempty",
    );
    expect(() => validateMotionAnimation(motion, [animation({ duration: Number.NaN })])).toThrow(
      "finite positive duration",
    );
    expect(() => validateMotionAnimation(motion, [animation({ rootEnd: [Number.NaN, 0, 0] })]))
      .toThrow("finite keyframes");
  });

  it("enforces transparent repeat seam thresholds", () => {
    const repeat = definition({ loop: "repeat" });
    expect(MAX_REPEAT_VECTOR_SEAM).toBe(0.02);
    expect(MAX_REPEAT_ROTATION_SEAM_RADIANS).toBe(0.05);
    expect(() => validateMotionPhysicalPolicy(
      repeat,
      animation({ rootEnd: [MAX_REPEAT_VECTOR_SEAM + 0.001, 0, 0] }),
    )).toThrow("vector loop seam");
    expect(() => validateMotionPhysicalPolicy(
      repeat,
      animation({ rotationRadians: MAX_REPEAT_ROTATION_SEAM_RADIANS + 0.001 }),
    )).toThrow("rotation loop seam");
  });

  it("enforces net in-place root displacement for production motions", () => {
    expect(MAX_IN_PLACE_ROOT_DISPLACEMENT).toBe(0.05);
    const displaced = animation({
      rootEnd: [MAX_IN_PLACE_ROOT_DISPLACEMENT + 0.001, 0, 0],
    });

    expect(() => validateMotionPhysicalPolicy(definition(), displaced)).toThrow(
      "in-place root displacement",
    );
    expect(() => validateMotionPhysicalPolicy(
      definition({ availability: "quarantined" }),
      displaced,
    )).not.toThrow();
  });

  it("rejects empty or nonfinite retargeted clips for either avatar", () => {
    const motion = definition();
    expect(() => validateRetargetedMotionClip(
      motion,
      "male",
      new AnimationClip("test_motion", 0, []),
    )).toThrow("male");
    expect(() => validateRetargetedMotionClip(
      motion,
      "female",
      new AnimationClip("test_motion", 1, [
        new NumberKeyframeTrack(".weight", [0, 1], [0, Number.NaN]),
      ]),
    )).toThrow("finite keyframes");
  });
});

function definition(overrides = {}) {
  return {
    id: "test_motion",
    loop: "once",
    rootPolicy: "inPlace",
    availability: "enabled",
    ...overrides,
  };
}

function animation({
  duration = 1,
  includeTracks = true,
  rootEnd = [0, 0, 0],
  rotationRadians = 0,
} = {}) {
  const result = new VRMAnimation();
  result.duration = duration;
  if (!includeTracks) {
    return result;
  }
  result.humanoidTracks.translation.set(
    "hips",
    new VectorKeyframeTrack(
      "hips.position",
      [0, 1],
      [0, 0, 0, ...rootEnd],
    ),
  );
  result.humanoidTracks.rotation.set(
    "hips",
    new QuaternionKeyframeTrack(
      "hips.quaternion",
      [0, 1],
      [
        0, 0, 0, 1,
        0, Math.sin(rotationRadians / 2), 0, Math.cos(rotationRadians / 2),
      ],
    ),
  );
  return result;
}
