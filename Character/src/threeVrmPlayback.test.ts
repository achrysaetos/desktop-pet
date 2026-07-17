import {
  Group,
  NumberKeyframeTrack,
  QuaternionKeyframeTrack,
  VectorKeyframeTrack,
} from "three";
import type { VRM } from "@pixiv/three-vrm";
import { VRMAnimation } from "@pixiv/three-vrm-animation";
import { describe, expect, it, vi } from "vitest";

import { THREE_VRM_PLAYBACK } from "./threeVrmPlayback";

describe("THREE_VRM_PLAYBACK", () => {
  it("keeps only humanoid body tracks when source VRMA contains facial tracks", () => {
    const scene = new Group();
    const hips = new Group();
    hips.name = "normalizedHips";
    scene.add(hips);

    const animation = new VRMAnimation();
    animation.duration = 1;
    animation.restHipsPosition.set(0, 1, 0);
    animation.humanoidTracks.translation.set(
      "hips",
      new VectorKeyframeTrack("hips.position", [0, 1], [0, 1, 0, 0, 1, 0]),
    );
    animation.humanoidTracks.rotation.set(
      "hips",
      new QuaternionKeyframeTrack(
        "hips.quaternion",
        [0, 1],
        [0, 0, 0, 1, 0, 0, 0, 1],
      ),
    );
    animation.expressionTracks.preset.set(
      "happy",
      new NumberKeyframeTrack("happy", [0, 1], [0, 1]),
    );
    animation.lookAtTrack = new QuaternionKeyframeTrack(
      "lookAt.quaternion",
      [0, 1],
      [0, 0, 0, 1, 0, 0, 0, 1],
    );

    const vrm = {
      scene,
      humanoid: {
        getNormalizedBoneNode: () => hips,
        normalizedRestPose: { hips: { position: [0, 1, 0] } },
      },
      meta: { metaVersion: "1" },
      expressionManager: {},
      lookAt: {},
    } as unknown as VRM;
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);

    const clip = THREE_VRM_PLAYBACK.createClip(
      "standing_idle",
      animation,
      vrm,
    );

    expect(clip.tracks.map(({ name }) => name)).toEqual([
      "normalizedHips.position",
      "normalizedHips.quaternion",
    ]);
    expect(scene.children).toEqual([hips]);
    expect(warn).not.toHaveBeenCalled();
    warn.mockRestore();
  });
});
