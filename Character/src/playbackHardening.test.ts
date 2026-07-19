import {
  AnimationClip,
  AnimationMixer,
  Group,
  NumberKeyframeTrack,
  Scene,
} from "three";
import { VRMUtils, type VRM } from "@pixiv/three-vrm";
import { VRMAnimation } from "@pixiv/three-vrm-animation";
import { describe, expect, it, vi } from "vitest";

import {
  AnimationController,
  type AnimationAssets,
  type PlaybackAdapters,
} from "./animationController";
import { type MotionId } from "./catalog";
import { THREE_VRM_PLAYBACK } from "./threeVrmPlayback";

describe("production VRM playback hardening", () => {
  it("prepares production avatars and disables frustum culling", () => {
    const scene = new Group();
    const meshLike = new Group();
    scene.add(meshLike);
    const removeVertices = vi
      .spyOn(VRMUtils, "removeUnnecessaryVertices")
      .mockImplementation(() => undefined);
    const combineSkeletons = vi
      .spyOn(VRMUtils, "combineSkeletons")
      .mockImplementation(() => undefined);
    const vrm = { scene } as VRM;

    THREE_VRM_PLAYBACK.prepareVrm(vrm);

    expect(removeVertices).toHaveBeenCalledWith(scene);
    expect(combineSkeletons).toHaveBeenCalledWith(scene);
    expect(scene.frustumCulled).toBe(false);
    expect(meshLike.frustumCulled).toBe(false);
    removeVertices.mockRestore();
    combineSkeletons.mockRestore();
  });

  it.each(["clip", "action"] as const)(
    "caches optional %s construction failure as unavailable and preserves playback",
    async (failure) => {
    const scene = new Scene();
    const vrm = fakeVrm();
    const mixer = new AnimationMixer(vrm.scene);
    const stopAllAction = vi.spyOn(mixer, "stopAllAction");
    const uncacheClip = vi.spyOn(mixer, "uncacheClip");
    const uncacheRoot = vi.spyOn(mixer, "uncacheRoot");
    const realClipAction = mixer.clipAction.bind(mixer);
    const clipAction = vi.spyOn(mixer, "clipAction").mockImplementation((...args) => {
      if (
        failure === "action" &&
        typeof args[0] !== "string" &&
        args[0].name === "v2_thinking"
      ) {
        throw new Error("action failed");
      }
      return realClipAction(...args);
    });
    const disposed: VRM[] = [];
    let created = 0;
    const controller = new AnimationController({
      scene,
      assets: assetsFor(vrm),
      adapters: {
        createMixer: () => mixer,
        createClip: (id) => {
          created += 1;
          if (failure === "clip" && id === "v2_thinking") {
            throw new Error("clip failed");
          }
          return clip(id);
        },
        prepareVrm: vi.fn(),
        disposeVrm: (candidate) => disposed.push(candidate),
      },
    });

    await expect(controller.initialize("female")).resolves.toBe("applied");
    await expect(controller.requestMotion("v2_thinking")).resolves.toBe(
      "unavailable",
    );
    await expect(controller.requestMotion("v2_thinking")).resolves.toBe(
      "unavailable",
    );
    expect(controller.snapshot.motion).toBe("standing_idle");
    expect(created).toBe(2);
    expect(clipAction).toHaveBeenCalledTimes(1 + (failure === "action" ? 1 : 0));
    controller.dispose();

    expect(stopAllAction).toHaveBeenCalledOnce();
    expect(uncacheClip).toHaveBeenCalledTimes(failure === "action" ? 2 : 1);
    expect(uncacheRoot).toHaveBeenCalledWith(vrm.scene);
    expect(disposed).toEqual([vrm]);
    expect(scene.children).toEqual([]);
    },
  );

  it("ticks mixer, behavior expressions and gaze, then the VRM exactly once", async () => {
    const vrm = fakeVrm();
    const calls: string[] = [];
    const mixer = new AnimationMixer(vrm.scene);
    vi.spyOn(mixer, "update").mockImplementation(() => {
      calls.push("mixer");
      return mixer;
    });
    vi.mocked(vrm.update).mockImplementation(() => calls.push("vrm"));
    const adapters: PlaybackAdapters = {
      createMixer: () => mixer,
      createClip: (id) => clip(id),
      prepareVrm: vi.fn(),
      disposeVrm: vi.fn(),
    };
    const controller = new AnimationController({
      scene: new Scene(),
      assets: assetsFor(vrm),
      adapters,
      applyBehavior: () => calls.push("behavior"),
    });
    await controller.initialize("female");

    controller.update(0.016);

    expect(calls).toEqual(["mixer", "behavior", "vrm"]);
    expect(vrm.update).toHaveBeenCalledOnce();
  });

  it("resets spring bones on the active avatar after a resume", async () => {
    const vrm = fakeVrm();
    const reset = vi.fn();
    Object.assign(vrm, { springBoneManager: { reset } });
    const controller = new AnimationController({
      scene: new Scene(),
      assets: assetsFor(vrm),
      adapters: {
        createMixer: (root) => new AnimationMixer(root),
        createClip: (id) => clip(id),
        prepareVrm: vi.fn(),
        disposeVrm: vi.fn(),
      },
    });
    await controller.initialize("female");

    controller.resetSpringBones();

    expect(reset).toHaveBeenCalledOnce();
  });
});

function fakeVrm(): VRM {
  return {
    scene: new Group(),
    update: vi.fn(),
  } as unknown as VRM;
}

function assetsFor(vrm: VRM): AnimationAssets {
  const motions = new Map<MotionId, VRMAnimation>();
  return {
    loadAvatar: vi.fn(async () => vrm),
    loadBootstrap: vi.fn(async () => undefined),
    loadMotion: vi.fn(async (id) => {
      let animation = motions.get(id);
      if (animation === undefined) {
        animation = new VRMAnimation();
        motions.set(id, animation);
      }
      return animation;
    }),
    motionStatus: vi.fn((): "loaded" => "loaded"),
  };
}

function clip(id: MotionId): AnimationClip {
  return new AnimationClip(id, 1, [
    new NumberKeyframeTrack(".position[x]", [0, 1], [0, 1]),
  ]);
}
