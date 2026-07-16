import {
  AnimationClip,
  AnimationMixer,
  Group,
  NumberKeyframeTrack,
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

function createHarness() {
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
    createMixer(root) {
      const mixer = new AnimationMixer(root);
      mixers.push(mixer);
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
  const controller = new AnimationController({
    scene,
    assets,
    adapters,
    onStateChange: (snapshot) => snapshots.push(snapshot),
    onAvatarCommitted: (vrm) => committed.push(vrm),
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
    expect(harness.clips.size).toBe(7);
    expect(harness.scene.children).toEqual([harness.avatars.female.scene]);
    expect(harness.committed).toEqual([harness.avatars.female]);
    expect(harness.controller.snapshot).toEqual({
      avatar: "female",
      requestedAvatar: null,
      motion: "model_pose",
      loading: false,
      error: null,
    });

    const mixer = harness.mixers[0];
    const poseClip = harness.clips.get("model_pose");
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
    expect(harness.createdClips).toHaveLength(14);
    expect(harness.createdClips.slice(7).map(({ vrm }) => vrm)).toEqual(
      Array(7).fill(harness.avatars.male),
    );
    expect(harness.disposed).toEqual([harness.avatars.female]);
    expect(harness.scene.children).toEqual([harness.avatars.male.scene]);
    expect(harness.controller.snapshot).toMatchObject({
      avatar: "male",
      requestedAvatar: null,
      motion: "model_pose",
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
    expect(harness.createdClips).toHaveLength(7);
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
      motion: "model_pose",
      loading: false,
      error: "male unavailable",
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
    const pose = mixer.existingAction(harness.clips.get("model_pose")!)!;

    harness.controller.requestMotion("greeting");
    const greeting = mixer.existingAction(harness.clips.get("greeting")!)!;
    harness.controller.update(0.125);

    expect(harness.controller.snapshot.motion).toBe("greeting");
    expect(pose.isRunning()).toBe(true);
    expect(greeting.isRunning()).toBe(true);
    expect(pose.getEffectiveWeight()).toBeCloseTo(0.5, 5);
    expect(greeting.getEffectiveWeight()).toBeCloseTo(0.5, 5);
    expect(greeting.clampWhenFinished).toBe(true);
    expect(harness.avatars.female.update).toHaveBeenCalledWith(0.125);

    harness.controller.update(0.125);

    expect(pose.isRunning()).toBe(false);
    expect(greeting.isRunning()).toBe(true);
    expect(greeting.getEffectiveWeight()).toBeCloseTo(1, 5);
  });

  it("serializes rapid requests and keeps only the latest pending motion", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("greeting");
    harness.controller.update(0.125);
    harness.controller.requestMotion("peace_sign");
    harness.controller.requestMotion("spin");
    harness.controller.update(0.125);

    const pose = mixer.existingAction(harness.clips.get("model_pose")!)!;
    const greeting = mixer.existingAction(harness.clips.get("greeting")!)!;
    const peace = mixer.existingAction(harness.clips.get("peace_sign")!)!;
    const spin = mixer.existingAction(harness.clips.get("spin")!)!;
    expect(harness.controller.snapshot.motion).toBe("spin");
    expect(pose.isRunning()).toBe(false);
    expect(greeting.isRunning()).toBe(true);
    expect(peace.isRunning()).toBe(false);
    expect(spin.isRunning()).toBe(true);

    harness.controller.update(0.25);

    expect(greeting.isRunning()).toBe(false);
    expect(peace.isRunning()).toBe(false);
    expect(spin.isRunning()).toBe(true);
  });

  it("coalesces a duplicate request for the active one-shot", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("greeting");
    harness.controller.update(0.25);
    harness.controller.update(1);
    const greeting = mixer.existingAction(harness.clips.get("greeting")!)!;
    const timeBeforeDuplicate = greeting.time;

    harness.controller.requestMotion("greeting");

    expect(greeting.time).toBe(timeBeforeDuplicate);
    expect(harness.controller.snapshot.motion).toBe("greeting");
  });

  it("returns a completed one-shot to the previous persistent motion", async () => {
    const harness = createHarness();
    harness.durations.set("greeting", 0.5);
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const pose = mixer.existingAction(harness.clips.get("model_pose")!)!;
    const greeting = mixer.existingAction(harness.clips.get("greeting")!)!;

    harness.controller.requestMotion("greeting");
    harness.controller.update(0.25);
    harness.controller.update(0.3);

    expect(harness.controller.snapshot.motion).toBe("model_pose");
    expect(greeting.paused).toBe(true);
    expect(greeting.isScheduled()).toBe(true);
    expect(pose.isRunning()).toBe(true);

    harness.controller.update(0.25);

    expect(greeting.isRunning()).toBe(false);
    expect(pose.isRunning()).toBe(true);
  });

  it("ignores a finished event from a superseded one-shot", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("greeting");
    harness.controller.update(0.25);
    const greeting = mixer.existingAction(harness.clips.get("greeting")!)!;
    harness.controller.requestMotion("spin");
    mixer.dispatchEvent({ type: "finished", action: greeting, direction: 1 });
    harness.controller.update(0.25);

    expect(harness.controller.snapshot.motion).toBe("spin");
  });

  it("resets a replacement avatar and ignores finished events from its old mixer", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const oldMixer = harness.mixers[0]!;

    harness.controller.requestMotion("greeting");
    harness.controller.update(0.25);
    const oldGreeting = oldMixer.existingAction(
      harness.clips.get("greeting")!,
    )!;

    await harness.controller.switchAvatar("male");
    const newMixer = harness.mixers[1]!;
    const newPose = newMixer.existingAction(harness.clips.get("model_pose")!)!;
    oldMixer.dispatchEvent({
      type: "finished",
      action: oldGreeting,
      direction: 1,
    });
    harness.controller.update(0.25);

    expect(harness.controller.snapshot.motion).toBe("model_pose");
    expect(oldGreeting.isRunning()).toBe(false);
    expect(newPose.isRunning()).toBe(true);
  });

  it("preserves one-shot return when a pending motion is cancelled back to the fade target", async () => {
    const harness = createHarness();
    harness.durations.set("greeting", 0.5);
    await harness.controller.initialize("female");

    harness.controller.requestMotion("greeting");
    harness.controller.update(0.125);
    harness.controller.requestMotion("spin");
    harness.controller.requestMotion("greeting");
    harness.controller.update(0.125);
    harness.controller.update(0.3);

    expect(harness.controller.snapshot.motion).toBe("model_pose");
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
