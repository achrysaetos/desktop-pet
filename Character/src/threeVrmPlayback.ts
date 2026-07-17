import { AnimationClip, AnimationMixer } from "three";
import { VRMUtils } from "@pixiv/three-vrm";
import {
  createVRMAnimationHumanoidTracks,
} from "@pixiv/three-vrm-animation";

import type { PlaybackAdapters } from "./animationController";

export const THREE_VRM_PLAYBACK: PlaybackAdapters = {
  createMixer: (root) => new AnimationMixer(root),
  createClip: (id, animation, vrm) => {
    const tracks = [];
    const humanoidTracks = createVRMAnimationHumanoidTracks(
      animation,
      vrm.humanoid,
      vrm.meta.metaVersion,
    );
    tracks.push(...humanoidTracks.translation.values());
    tracks.push(...humanoidTracks.rotation.values());

    return new AnimationClip(id, animation.duration, tracks);
  },
  disposeVrm: (vrm) => VRMUtils.deepDispose(vrm.scene),
};
