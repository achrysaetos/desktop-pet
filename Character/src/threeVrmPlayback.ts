import { AnimationClip, AnimationMixer, type Object3D } from "three";
import { VRMUtils, type VRM } from "@pixiv/three-vrm";
import {
  createVRMAnimationHumanoidTracks,
} from "@pixiv/three-vrm-animation";

import type { PlaybackAdapters } from "./animationController";

const disposedVrms = new WeakSet<VRM>();

export const THREE_VRM_PLAYBACK: PlaybackAdapters = {
  prepareVrm: (vrm) => {
    VRMUtils.removeUnnecessaryVertices(vrm.scene);
    VRMUtils.combineSkeletons(vrm.scene);
    VRMUtils.combineMorphs(vrm);
  },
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
  disposeVrm: (vrm) => {
    if (disposedVrms.has(vrm)) {
      return;
    }
    disposeObjectResources(vrm.scene);
    disposedVrms.add(vrm);
  },
};

interface Disposable {
  dispose(): void;
}

function disposeObjectResources(root: Object3D): void {
  const disposed = new Set<object>();
  root.traverse((object) => {
    const resourceOwner = object as Object3D & {
      geometry?: unknown;
      material?: unknown;
      skeleton?: unknown;
    };
    disposeOnce(resourceOwner.geometry, disposed);
    disposeOnce(resourceOwner.skeleton, disposed);
    disposeMaterials(resourceOwner.material, disposed);
  });
}

function disposeMaterials(value: unknown, disposed: Set<object>): void {
  if (Array.isArray(value)) {
    for (const material of value) {
      disposeMaterials(material, disposed);
    }
    return;
  }
  if (
    typeof value !== "object" ||
    value === null ||
    disposed.has(value)
  ) {
    return;
  }

  for (const property of Object.values(value)) {
    if (isTexture(property)) {
      disposeOnce(property, disposed);
    }
  }
  const uniforms = (value as { uniforms?: unknown }).uniforms;
  if (typeof uniforms === "object" && uniforms !== null) {
    for (const uniform of Object.values(uniforms)) {
      if (typeof uniform !== "object" || uniform === null) {
        continue;
      }
      const property = (uniform as { value?: unknown }).value;
      if (isTexture(property)) {
        disposeOnce(property, disposed);
      }
    }
  }
  disposeOnce(value, disposed);
}

function disposeOnce(value: unknown, disposed: Set<object>): void {
  if (!isDisposable(value) || disposed.has(value)) {
    return;
  }
  disposed.add(value);
  value.dispose();
}

function isDisposable(value: unknown): value is object & Disposable {
  return (
    typeof value === "object" &&
    value !== null &&
    typeof (value as Partial<Disposable>).dispose === "function"
  );
}

function isTexture(value: unknown): value is object & Disposable {
  return (
    typeof value === "object" &&
    value !== null &&
    (value as { isTexture?: unknown }).isTexture === true &&
    isDisposable(value)
  );
}
