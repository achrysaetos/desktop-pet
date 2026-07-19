import type { AnimationClip } from "three";
import type { VRM } from "@pixiv/three-vrm";
import type { VRMAnimation } from "@pixiv/three-vrm-animation";

export function createCharacterAnimationClip(
  id: string,
  animation: VRMAnimation,
  vrm: VRM,
): AnimationClip;
