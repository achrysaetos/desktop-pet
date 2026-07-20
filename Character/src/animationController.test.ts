import {
  AnimationClip,
  AnimationMixer,
  Group,
  NumberKeyframeTrack,
  type Object3D,
  Scene,
} from "three";
import type { VRM } from "@pixiv/three-vrm";
import { VRMAnimation } from "@pixiv/three-vrm-animation";
import { describe, expect, it, vi } from "vitest";

import {
  AnimationController,
  type AnimationAssets,
  type PlaybackAdapters,
} from "./animationController";
import { MOTIONS, type AvatarId, type MotionId } from "./catalog";

function fakeVrm(name: string): VRM {
  const scene = new Group();
  scene.name = name;
  return { scene, update: vi.fn() } as unknown as VRM;
}

function motionMap(): ReadonlyMap<MotionId, VRMAnimation> {
  return new Map(
    MOTIONS.map(({ id }) => [id, new VRMAnimation()] as const),
  );
}

function syntheticClip(id: MotionId, duration = 10): AnimationClip {
  return new AnimationClip(id, duration, [
    new NumberKeyframeTrack(".position[x]", [0, duration], [0, 1]),
  ]);
}

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((resolvePromise, rejectPromise) => {
    resolve = resolvePromise;
    reject = rejectPromise;
  });
  return { promise, reject, resolve };
}

function createHarness(options: {
  preflightAvatar?: (vrm: VRM) => void;
  onMixerCreated?: (mixer: AnimationMixer, root: Object3D) => void;
} = {}) {
  const avatars = {
    female: fakeVrm("female"),
    male: fakeVrm("male"),
  } satisfies Record<AvatarId, VRM>;
  const motions = motionMap();
  const loadMotions = vi.fn(async () => motions);
  const loadAvatar = vi.fn(async (id: AvatarId) => avatars[id]);
  const assets: AnimationAssets = { loadMotions, loadAvatar };
  const mixers: AnimationMixer[] = [];
  const clips = new Map<MotionId, AnimationClip>();
  const durations = new Map<MotionId, number>();
  const createdClips: Array<{
    id: MotionId;
    clip: AnimationClip;
    vrm: VRM;
  }> = [];
  const disposed: VRM[] = [];
  const adapters: PlaybackAdapters = {
    prepareVrm(vrm) {
      vrm.scene.traverse((object) => {
        object.frustumCulled = false;
      });
    },
    createMixer(root) {
      const mixer = new AnimationMixer(root);
      mixers.push(mixer);
      options.onMixerCreated?.(mixer, root);
      return mixer;
    },
    createClip: vi.fn((id, _animation, vrm) => {
      const clip = syntheticClip(id, durations.get(id) ?? 10);
      clips.set(id, clip);
      createdClips.push({ id, clip, vrm });
      return clip;
    }),
    disposeVrm(vrm) {
      disposed.push(vrm);
    },
  };
  const scene = new Scene();
  const snapshots: unknown[] = [];
  const committed: VRM[] = [];
  const transitionStarts: MotionId[] = [];
  const controller = new AnimationController({
    scene,
    assets,
    adapters,
    onStateChange: (snapshot) => snapshots.push(snapshot),
    preflightAvatar: options.preflightAvatar ?? ((vrm) => committed.push(vrm)),
    onTransitionStarted: (id) => transitionStarts.push(id),
  });

  return {
    adapters,
    assets,
    avatars,
    clips,
    committed,
    controller,
    createdClips,
    disposed,
    durations,
    loadAvatar,
    loadMotions,
    mixers,
    motions,
    scene,
    snapshots,
    transitionStarts,
  };
}

describe("AnimationController", () => {
  it("initializes every action and starts the persistent pose", async () => {
    const harness = createHarness();

    await expect(harness.controller.initialize("female")).resolves.toBe(
      "applied",
    );

    expect(harness.assets.loadMotions).toHaveBeenCalledOnce();
    expect(harness.assets.loadAvatar).toHaveBeenCalledWith("female");
    expect(harness.clips.size).toBe(MOTIONS.length);
    expect(harness.scene.children).toEqual([harness.avatars.female.scene]);
    expect(harness.committed).toEqual([harness.avatars.female]);
    expect(harness.controller.snapshot).toEqual({
      avatar: "female",
      requestedAvatar: null,
      motion: "standing_idle",
      loading: false,
      error: null,
    });

    const mixer = harness.mixers[0];
    const poseClip = harness.clips.get("standing_idle");
    expect(mixer).toBeDefined();
    expect(poseClip).toBeDefined();
    expect(mixer?.existingAction(poseClip!)).toMatchObject({
      clampWhenFinished: false,
    });
    expect(mixer?.existingAction(poseClip!)?.isRunning()).toBe(true);
  });

  it("rebuilds clips for an accepted avatar without reloading motions", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");

    await expect(harness.controller.switchAvatar("male")).resolves.toBe(
      "applied",
    );

    expect(harness.assets.loadMotions).toHaveBeenCalledOnce();
    expect(harness.assets.loadAvatar).toHaveBeenNthCalledWith(2, "male");
    expect(harness.createdClips).toHaveLength(MOTIONS.length * 2);
    expect(harness.createdClips.slice(MOTIONS.length).map(({ vrm }) => vrm)).toEqual(
      Array(MOTIONS.length).fill(harness.avatars.male),
    );
    expect(harness.disposed).toEqual([harness.avatars.female]);
    expect(harness.scene.children).toEqual([harness.avatars.male.scene]);
    expect(harness.controller.snapshot).toMatchObject({
      avatar: "male",
      requestedAvatar: null,
      motion: "standing_idle",
      loading: false,
      error: null,
    });
  });

  it("coalesces duplicate loads and disposes a completion superseded by the current avatar", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const pendingMale = deferred<VRM>();
    harness.loadAvatar.mockImplementation(async (id) =>
      id === "male" ? pendingMale.promise : harness.avatars[id],
    );

    const first = harness.controller.switchAvatar("male");
    const duplicate = harness.controller.switchAvatar("male");

    expect(duplicate).toBe(first);
    await expect(harness.controller.switchAvatar("female")).resolves.toBe(
      "applied",
    );
    pendingMale.resolve(harness.avatars.male);
    await expect(first).resolves.toBe("superseded");

    expect(harness.loadAvatar).toHaveBeenCalledTimes(2);
    expect(harness.createdClips).toHaveLength(MOTIONS.length);
    expect(harness.disposed).toEqual([harness.avatars.male]);
    expect(harness.scene.children).toEqual([harness.avatars.female.scene]);
    expect(harness.controller.snapshot).toMatchObject({
      avatar: "female",
      requestedAvatar: null,
      loading: false,
      error: null,
    });
  });

  it("retains the current avatar when the latest replacement fails", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    harness.loadAvatar.mockRejectedValueOnce(new Error("male unavailable"));

    await expect(harness.controller.switchAvatar("male")).rejects.toThrow(
      "male unavailable",
    );

    expect(harness.scene.children).toEqual([harness.avatars.female.scene]);
    expect(harness.disposed).toEqual([]);
    expect(harness.controller.snapshot).toMatchObject({
      avatar: "female",
      requestedAvatar: null,
      motion: "standing_idle",
      loading: false,
      error: "male unavailable",
    });
  });

  it("keeps the previous bundle when replacement preflight fails", async () => {
    let candidateMixer: AnimationMixer | null = null;
    const harness = createHarness({
      preflightAvatar: (vrm) => {
        if (vrm.scene.name === "male") {
          throw new Error("male framing failed");
        }
      },
      onMixerCreated: (mixer, root) => {
        if (root.name === "male") {
          candidateMixer = mixer;
          vi.spyOn(mixer, "stopAllAction");
          vi.spyOn(mixer, "uncacheRoot");
        }
      },
    });
    await harness.controller.initialize("female");
    const previousMixer = harness.mixers[0]!;
    const previousStop = vi.spyOn(previousMixer, "stopAllAction");
    const previousUncache = vi.spyOn(previousMixer, "uncacheRoot");

    await expect(harness.controller.switchAvatar("male")).rejects.toThrow(
      "male framing failed",
    );

    expect(harness.scene.children).toEqual([harness.avatars.female.scene]);
    expect(previousStop).not.toHaveBeenCalled();
    expect(previousUncache).not.toHaveBeenCalled();
    expect(harness.disposed).toEqual([harness.avatars.male]);
    expect(candidateMixer).not.toBeNull();
    expect(vi.mocked(candidateMixer!.stopAllAction)).toHaveBeenCalledOnce();
    expect(vi.mocked(candidateMixer!.uncacheRoot)).toHaveBeenCalledOnce();
    expect(harness.controller.snapshot).toMatchObject({
      avatar: "female",
      motion: "standing_idle",
      requestedAvatar: null,
      loading: false,
      error: "male framing failed",
    });
  });

  it("ignores a failure from a superseded avatar request", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const pendingMale = deferred<VRM>();
    harness.loadAvatar.mockImplementation(async (id) =>
      id === "male" ? pendingMale.promise : harness.avatars[id],
    );

    const stale = harness.controller.switchAvatar("male");
    await harness.controller.switchAvatar("female");
    pendingMale.reject(new Error("late failure"));

    await expect(stale).resolves.toBe("superseded");
    expect(harness.controller.snapshot).toMatchObject({
      avatar: "female",
      requestedAvatar: null,
      loading: false,
      error: null,
    });
  });

  it("crossfades to a one-shot and stops the source after the fade", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const pose = mixer.existingAction(harness.clips.get("standing_idle")!)!;

    harness.controller.requestMotion("arms_dance");
    const arms_dance = mixer.existingAction(harness.clips.get("arms_dance")!)!;
    harness.controller.update(0.125);

    expect(harness.controller.snapshot.motion).toBe("arms_dance");
    expect(pose.isRunning()).toBe(true);
    expect(arms_dance.isRunning()).toBe(true);
    expect(pose.getEffectiveWeight()).toBeCloseTo(0.5, 5);
    expect(arms_dance.getEffectiveWeight()).toBeCloseTo(0.5, 5);
    expect(arms_dance.clampWhenFinished).toBe(true);
    expect(harness.avatars.female.update).toHaveBeenCalledWith(0.125);

    harness.controller.update(0.125);

    expect(pose.isRunning()).toBe(false);
    expect(arms_dance.isRunning()).toBe(true);
    expect(arms_dance.getEffectiveWeight()).toBeCloseTo(1, 5);
  });

  it("serializes rapid requests and keeps only the latest pending motion", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.125);
    harness.controller.requestMotion("standing_greeting");
    harness.controller.requestMotion("snake_dance");
    harness.controller.update(0.125);

    const pose = mixer.existingAction(harness.clips.get("standing_idle")!)!;
    const arms_dance = mixer.existingAction(harness.clips.get("arms_dance")!)!;
    const standingGreeting = mixer.existingAction(harness.clips.get("standing_greeting")!)!;
    const snake_dance = mixer.existingAction(harness.clips.get("snake_dance")!)!;
    expect(harness.controller.snapshot.motion).toBe("snake_dance");
    expect(pose.isRunning()).toBe(false);
    expect(arms_dance.isRunning()).toBe(true);
    expect(standingGreeting.isRunning()).toBe(false);
    expect(snake_dance.isRunning()).toBe(true);

    harness.controller.update(0.25);

    expect(arms_dance.isRunning()).toBe(false);
    expect(standingGreeting.isRunning()).toBe(false);
    expect(snake_dance.isRunning()).toBe(true);
  });

  it("notifies when a queued transition actually starts", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");

    harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.125);
    harness.controller.requestMotion("snake_dance");

    expect(harness.transitionStarts).toEqual(["arms_dance"]);
    harness.controller.update(0.125);
    expect(harness.transitionStarts).toEqual(["arms_dance", "snake_dance"]);
  });

  it("coalesces a duplicate request for the active one-shot", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.25);
    harness.controller.update(1);
    const arms_dance = mixer.existingAction(harness.clips.get("arms_dance")!)!;
    const timeBeforeDuplicate = arms_dance.time;

    harness.controller.requestMotion("arms_dance");

    expect(arms_dance.time).toBe(timeBeforeDuplicate);
    expect(harness.controller.snapshot.motion).toBe("arms_dance");
  });

  it("returns a completed one-shot to the previous persistent motion", async () => {
    const harness = createHarness();
    harness.durations.set("arms_dance", 0.5);
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const pose = mixer.existingAction(harness.clips.get("standing_idle")!)!;
    const arms_dance = mixer.existingAction(harness.clips.get("arms_dance")!)!;

    harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.25);
    harness.controller.update(0.3);

    expect(harness.controller.snapshot.motion).toBe("standing_idle");
    expect(arms_dance.paused).toBe(true);
    expect(arms_dance.isScheduled()).toBe(true);
    expect(pose.isRunning()).toBe(true);

    harness.controller.update(0.25);

    expect(arms_dance.isRunning()).toBe(false);
    expect(pose.isRunning()).toBe(true);
  });

  it("notifies when a completed one-shot starts its return crossfade", async () => {
    const harness = createHarness();
    harness.durations.set("arms_dance", 0.5);
    await harness.controller.initialize("female");

    harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.25);
    harness.controller.update(0.3);

    expect(harness.transitionStarts).toEqual(["arms_dance", "standing_idle"]);
  });

  it("ignores a finished event from a superseded one-shot", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.25);
    const arms_dance = mixer.existingAction(harness.clips.get("arms_dance")!)!;
    harness.controller.requestMotion("snake_dance");
    mixer.dispatchEvent({ type: "finished", action: arms_dance, direction: 1 });
    harness.controller.update(0.25);

    expect(harness.controller.snapshot.motion).toBe("snake_dance");
  });

  it("resets a replacement avatar and ignores finished events from its old mixer", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const oldMixer = harness.mixers[0]!;

    harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.25);
    const oldGreeting = oldMixer.existingAction(
      harness.clips.get("arms_dance")!,
    )!;

    await harness.controller.switchAvatar("male");
    const newMixer = harness.mixers[1]!;
    const newPose = newMixer.existingAction(harness.clips.get("standing_idle")!)!;
    oldMixer.dispatchEvent({
      type: "finished",
      action: oldGreeting,
      direction: 1,
    });
    harness.controller.update(0.25);

    expect(harness.controller.snapshot.motion).toBe("standing_idle");
    expect(oldGreeting.isRunning()).toBe(false);
    expect(newPose.isRunning()).toBe(true);
  });

  it("preserves one-shot return when a pending motion is cancelled back to the fade target", async () => {
    const harness = createHarness();
    harness.durations.set("arms_dance", 0.5);
    await harness.controller.initialize("female");

    harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.125);
    harness.controller.requestMotion("snake_dance");
    harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.125);
    harness.controller.update(0.3);

    expect(harness.controller.snapshot.motion).toBe("standing_idle");
  });

  it("stops, uncaches, removes, and disposes its active avatar exactly once", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const stopAllAction = vi.spyOn(mixer, "stopAllAction");
    const uncacheRoot = vi.spyOn(mixer, "uncacheRoot");
    const removeEventListener = vi.spyOn(mixer, "removeEventListener");

    harness.controller.dispose();
    harness.controller.dispose();

    expect(stopAllAction).toHaveBeenCalledOnce();
    expect(uncacheRoot).toHaveBeenCalledOnce();
    expect(uncacheRoot).toHaveBeenCalledWith(harness.avatars.female.scene);
    expect(removeEventListener).toHaveBeenCalledOnce();
    expect(harness.scene.children).toEqual([]);
    expect(harness.disposed).toEqual([harness.avatars.female]);
    expect(harness.controller.snapshot).toEqual({
      avatar: null,
      requestedAvatar: null,
      motion: null,
      loading: false,
      error: null,
    });
  });
});
