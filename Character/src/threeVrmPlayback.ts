import { AnimationMixer } from "three";
import { VRMUtils } from "@pixiv/three-vrm";

import type { PlaybackAdapters } from "./animationController";
import { createCharacterAnimationClip } from "./vrmClipFactory.mjs";

export const THREE_VRM_PLAYBACK: PlaybackAdapters = {
  prepareVrm: (vrm) => {
    VRMUtils.removeUnnecessaryVertices(vrm.scene);
    VRMUtils.combineSkeletons(vrm.scene);
    vrm.scene.traverse((object) => {
      object.frustumCulled = false;
    });
  },
  createMixer: (root) => new AnimationMixer(root),
  createClip: createCharacterAnimationClip,
  disposeVrm: (vrm) => VRMUtils.deepDispose(vrm.scene),
};
