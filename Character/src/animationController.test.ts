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
  type OneShotLifecycleEvent,
  type PlaybackAdapters,
} from "./animationController";
import { MOTIONS, type AvatarId, type MotionId } from "./catalog";

const ignoreLifecycle = (): void => undefined;

function fakeVrm(name: string): VRM {
  const scene = new Group();
  scene.name = name;
  return {
    scene,
    update: vi.fn(),
    humanoid: { resetNormalizedPose: vi.fn() },
  } as unknown as VRM;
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
    motionDefinitions: MOTIONS,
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
  it("initializes reduced motion into a normalized mixer-free static pose", async () => {
    const harness = createHarness();
    harness.controller.setReducedMotion(true);

    await harness.controller.initialize("female");

    expect(harness.createdClips).toHaveLength(7);
    expect(harness.controller.snapshot.motion).toBeNull();
    expect(harness.avatars.female.humanoid.resetNormalizedPose).toHaveBeenCalledOnce();
    expect([...harness.clips.values()].every((clip) =>
      !harness.mixers[0]!.existingAction(clip)?.isRunning()
    )).toBe(true);
  });

  it("cancels once into reduced motion, suppresses one-shots, and safely resumes idle", async () => {
    const harness = createHarness();
    const lifecycle: OneShotLifecycleEvent[] = [];
    await harness.controller.initialize("female");
    harness.controller.requestOneShot("acknowledging", 1, (event) => lifecycle.push(event));

    harness.controller.setReducedMotion(true);
    harness.controller.setReducedMotion(true);
    harness.controller.requestOneShot("fist_pump", 2, (event) => lifecycle.push(event));

    expect(lifecycle).toEqual([
      { generation: 1, phase: "started" },
      { generation: 1, phase: "cancelled" },
      { generation: 2, phase: "cancelled" },
    ]);
    expect(harness.controller.snapshot.motion).toBeNull();

    harness.controller.setReducedMotion(false);

    expect(harness.controller.snapshot.motion).toBe("breathing_idle");
    const idle = harness.mixers[0]!.existingAction(
      harness.clips.get("breathing_idle")!,
    );
    expect(idle?.isRunning()).toBe(true);
  });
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
      motion: "breathing_idle",
      loading: false,
      error: null,
    });

    const mixer = harness.mixers[0];
    const poseClip = harness.clips.get("breathing_idle");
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
      motion: "breathing_idle",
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
      motion: "breathing_idle",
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
      motion: "breathing_idle",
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
    const pose = mixer.existingAction(harness.clips.get("breathing_idle")!)!;

    harness.controller.requestOneShot("acknowledging", 1, ignoreLifecycle);
    const arms_dance = mixer.existingAction(harness.clips.get("acknowledging")!)!;
    harness.controller.update(0.125);

    expect(harness.controller.snapshot.motion).toBe("acknowledging");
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

    harness.controller.requestOneShot("acknowledging", 1, ignoreLifecycle);
    harness.controller.update(0.125);
    harness.controller.requestOneShot("thinking", 2, ignoreLifecycle);
    harness.controller.requestOneShot("fist_pump", 3, ignoreLifecycle);
    harness.controller.update(0.125);

    const pose = mixer.existingAction(harness.clips.get("breathing_idle")!)!;
    const arms_dance = mixer.existingAction(harness.clips.get("acknowledging")!)!;
    const talking = mixer.existingAction(harness.clips.get("thinking")!)!;
    const snake_dance = mixer.existingAction(harness.clips.get("fist_pump")!)!;
    expect(harness.controller.snapshot.motion).toBe("fist_pump");
    expect(pose.isRunning()).toBe(false);
    expect(arms_dance.isRunning()).toBe(true);
    expect(talking.isRunning()).toBe(false);
    expect(snake_dance.isRunning()).toBe(true);

    harness.controller.update(0.25);

    expect(arms_dance.isRunning()).toBe(false);
    expect(talking.isRunning()).toBe(false);
    expect(snake_dance.isRunning()).toBe(true);
  });

  it("notifies when a queued transition actually starts", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");

    harness.controller.requestOneShot("acknowledging", 1, ignoreLifecycle);
    harness.controller.update(0.125);
    harness.controller.requestOneShot("fist_pump", 2, ignoreLifecycle);

    expect(harness.transitionStarts).toEqual(["acknowledging"]);
    harness.controller.update(0.125);
    expect(harness.transitionStarts).toEqual(["acknowledging", "fist_pump"]);
  });

  it("coalesces a duplicate request for the active one-shot", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    const lifecycle: OneShotLifecycleEvent[] = [];
    const notify = (event: OneShotLifecycleEvent): void => {
      lifecycle.push(event);
    };
    harness.controller.requestOneShot("acknowledging", 1, notify);
    harness.controller.update(0.25);
    harness.controller.update(1);
    const arms_dance = mixer.existingAction(harness.clips.get("acknowledging")!)!;
    const timeBeforeDuplicate = arms_dance.time;

    harness.controller.requestOneShot("acknowledging", 1, notify);

    expect(arms_dance.time).toBe(timeBeforeDuplicate);
    expect(harness.controller.snapshot.motion).toBe("acknowledging");
    expect(lifecycle).toEqual([{ generation: 1, phase: "started" }]);
  });

  it("returns a completed one-shot to the previous persistent motion", async () => {
    const harness = createHarness();
    harness.durations.set("acknowledging", 0.5);
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const pose = mixer.existingAction(harness.clips.get("breathing_idle")!)!;
    const arms_dance = mixer.existingAction(harness.clips.get("acknowledging")!)!;

    harness.controller.requestOneShot("acknowledging", 1, ignoreLifecycle);
    harness.controller.update(0.25);
    harness.controller.update(0.3);

    expect(harness.controller.snapshot.motion).toBe("breathing_idle");
    expect(arms_dance.paused).toBe(true);
    expect(arms_dance.isScheduled()).toBe(true);
    expect(pose.isRunning()).toBe(true);

    harness.controller.update(0.25);

    expect(arms_dance.isRunning()).toBe(false);
    expect(pose.isRunning()).toBe(true);
  });

  it("notifies when a completed one-shot starts its return crossfade", async () => {
    const harness = createHarness();
    harness.durations.set("acknowledging", 0.5);
    await harness.controller.initialize("female");

    harness.controller.requestOneShot("acknowledging", 1, ignoreLifecycle);
    harness.controller.update(0.25);
    harness.controller.update(0.3);

    expect(harness.transitionStarts).toEqual(["acknowledging", "breathing_idle"]);
  });

  it("ignores a finished event from a superseded one-shot", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestOneShot("acknowledging", 1, ignoreLifecycle);
    harness.controller.update(0.25);
    const arms_dance = mixer.existingAction(harness.clips.get("acknowledging")!)!;
    harness.controller.requestOneShot("fist_pump", 2, ignoreLifecycle);
    mixer.dispatchEvent({ type: "finished", action: arms_dance, direction: 1 });
    harness.controller.update(0.25);

    expect(harness.controller.snapshot.motion).toBe("fist_pump");
  });

  it("resets a replacement avatar and ignores finished events from its old mixer", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const oldMixer = harness.mixers[0]!;

    harness.controller.requestOneShot("acknowledging", 1, ignoreLifecycle);
    harness.controller.update(0.25);
    const oldGreeting = oldMixer.existingAction(
      harness.clips.get("acknowledging")!,
    )!;

    await harness.controller.switchAvatar("male");
    const newMixer = harness.mixers[1]!;
    const newPose = newMixer.existingAction(harness.clips.get("breathing_idle")!)!;
    oldMixer.dispatchEvent({
      type: "finished",
      action: oldGreeting,
      direction: 1,
    });
    harness.controller.update(0.25);

    expect(harness.controller.snapshot.motion).toBe("breathing_idle");
    expect(oldGreeting.isRunning()).toBe(false);
    expect(newPose.isRunning()).toBe(true);
  });

  it("returns to persistent when the latest request targets the current physical action", async () => {
    const harness = createHarness();
    harness.durations.set("acknowledging", 0.5);
    await harness.controller.initialize("female");

    harness.controller.requestOneShot("acknowledging", 1, ignoreLifecycle);
    harness.controller.update(0.125);
    harness.controller.requestOneShot("fist_pump", 2, ignoreLifecycle);
    harness.controller.requestOneShot("acknowledging", 3, ignoreLifecycle);
    harness.controller.update(0.125);
    harness.controller.update(0.3);
    harness.controller.update(0.3);

    expect(harness.controller.snapshot.motion).toBe("breathing_idle");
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

describe("AnimationController one-shot lifecycle", () => {
  function lifecycleHarness() {
    const harness = createHarness();
    const lifecycle: OneShotLifecycleEvent[] = [];
    const notify = (event: OneShotLifecycleEvent): void => {
      lifecycle.push(event);
    };
    return { ...harness, lifecycle, notify };
  }

  it("cancels a one-shot rejected before playback is ready without reporting started", () => {
    const harness = lifecycleHarness();

    harness.controller.requestOneShot("acknowledging", 1, harness.notify);

    expect(harness.lifecycle).toEqual([
      { generation: 1, phase: "cancelled" },
    ]);
  });

  it("reports started only when the latest queued one-shot actually begins", async () => {
    const harness = lifecycleHarness();
    await harness.controller.initialize("female");

    harness.controller.requestOneShot("acknowledging", 1, harness.notify);
    harness.controller.update(0.125);
    harness.controller.requestOneShot("fist_pump", 2, harness.notify);

    expect(harness.lifecycle).toEqual([
      { generation: 1, phase: "started" },
      { generation: 1, phase: "cancelled" },
    ]);

    harness.controller.update(0.125);

    expect(harness.lifecycle).toEqual([
      { generation: 1, phase: "started" },
      { generation: 1, phase: "cancelled" },
      { generation: 2, phase: "started" },
    ]);
  });

  it("cancels a displaced queued generation before starting only the latest request", async () => {
    const harness = lifecycleHarness();
    await harness.controller.initialize("female");

    harness.controller.requestOneShot("acknowledging", 1, harness.notify);
    harness.controller.update(0.125);
    harness.controller.requestOneShot("fist_pump", 2, harness.notify);
    harness.controller.requestOneShot("hand_raising", 3, harness.notify);

    expect(harness.lifecycle).toEqual([
      { generation: 1, phase: "started" },
      { generation: 1, phase: "cancelled" },
      { generation: 2, phase: "cancelled" },
    ]);

    harness.controller.update(0.125);
    expect(harness.lifecycle.at(-1)).toEqual({
      generation: 3,
      phase: "started",
    });
  });

  it("cancels a reentrant request during ordinary supersession without orphaning it", async () => {
    const harness = lifecycleHarness();
    await harness.controller.initialize("female");
    const lifecycle: OneShotLifecycleEvent[] = [];
    const notify = (event: OneShotLifecycleEvent): void => {
      lifecycle.push(event);
      if (event.generation === 1 && event.phase === "cancelled") {
        harness.controller.requestOneShot("acknowledging", 3, notify);
      }
    };

    harness.controller.requestOneShot("acknowledging", 1, notify);
    harness.controller.update(0.125);
    harness.controller.requestOneShot("fist_pump", 2, notify);

    expect(lifecycle).toEqual([
      { generation: 1, phase: "started" },
      { generation: 1, phase: "cancelled" },
      { generation: 3, phase: "cancelled" },
    ]);
    harness.controller.update(0.125);
    expect(lifecycle.at(-1)).toEqual({ generation: 2, phase: "started" });

    harness.controller.dispose();
    expect(lifecycle.filter(({ generation }) => generation === 3)).toEqual([
      { generation: 3, phase: "cancelled" },
    ]);
  });

  it("cancels a same-motion supersession rather than reusing action ownership", async () => {
    const harness = lifecycleHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const action = mixer.existingAction(harness.clips.get("acknowledging")!)!;

    harness.controller.requestOneShot("acknowledging", 1, harness.notify);
    harness.controller.update(0.5);
    harness.controller.requestOneShot("acknowledging", 2, harness.notify);
    mixer.dispatchEvent({ type: "finished", action, direction: 1 });
    harness.controller.update(0.25);

    expect(harness.lifecycle).toEqual([
      { generation: 1, phase: "started" },
      { generation: 1, phase: "cancelled" },
      { generation: 2, phase: "cancelled" },
    ]);
    expect(harness.controller.snapshot.motion).toBe("breathing_idle");
  });

  it("ignores a below-watermark generation without superseding its newer active owner", async () => {
    const harness = lifecycleHarness();
    await harness.controller.initialize("female");

    harness.controller.requestOneShot("acknowledging", 2, harness.notify);
    harness.controller.requestOneShot("fist_pump", 1, harness.notify);

    expect(harness.controller.snapshot.motion).toBe("acknowledging");
    expect(harness.lifecycle).toEqual([
      { generation: 2, phase: "started" },
    ]);
  });

  it("does not emit a second terminal event when a finished generation is reused below the watermark", async () => {
    const harness = lifecycleHarness();
    harness.durations.set("acknowledging", 0.5);
    await harness.controller.initialize("female");

    harness.controller.requestOneShot("acknowledging", 1, harness.notify);
    harness.controller.update(0.55);
    harness.controller.update(0.25);
    harness.controller.requestOneShot("fist_pump", 2, harness.notify);
    const beforeReuse = [...harness.lifecycle];

    harness.controller.requestOneShot("acknowledging", 1, harness.notify);

    expect(harness.lifecycle).toEqual(beforeReuse);
    expect(harness.controller.snapshot.motion).toBe("fist_pump");
    expect(harness.lifecycle.filter(({ generation }) => generation === 1))
      .toEqual([
        { generation: 1, phase: "started" },
        { generation: 1, phase: "finished" },
      ]);
  });

  it("does not emit a second terminal event when a cancelled generation is reused below the watermark", async () => {
    const harness = lifecycleHarness();
    await harness.controller.initialize("female");

    harness.controller.requestOneShot("acknowledging", 1, harness.notify);
    harness.controller.cancelOneShot(1);
    harness.controller.update(0.25);
    harness.controller.requestOneShot("fist_pump", 2, harness.notify);
    const beforeReuse = [...harness.lifecycle];

    harness.controller.requestOneShot("acknowledging", 1, harness.notify);

    expect(harness.lifecycle).toEqual(beforeReuse);
    expect(harness.lifecycle.filter(({ generation }) => generation === 1))
      .toEqual([
        { generation: 1, phase: "started" },
        { generation: 1, phase: "cancelled" },
      ]);
  });

  it("reports finished when the return-to-idle crossfade begins", async () => {
    const harness = lifecycleHarness();
    harness.durations.set("acknowledging", 0.5);
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const pose = mixer.existingAction(harness.clips.get("breathing_idle")!)!;
    const armsDance = mixer.existingAction(harness.clips.get("acknowledging")!)!;

    harness.controller.requestOneShot("acknowledging", 7, harness.notify);
    harness.controller.update(0.25);
    harness.controller.update(0.3);

    expect(harness.lifecycle).toEqual([
      { generation: 7, phase: "started" },
      { generation: 7, phase: "finished" },
    ]);
    expect(harness.controller.snapshot.motion).toBe("breathing_idle");
    expect(armsDance.paused).toBe(true);
    expect(armsDance.isScheduled()).toBe(true);
    expect(pose.isRunning()).toBe(true);
  });

  it("cancels an active one-shot explicitly exactly once", async () => {
    const harness = lifecycleHarness();
    await harness.controller.initialize("female");

    harness.controller.requestOneShot("acknowledging", 3, harness.notify);
    harness.controller.cancelOneShot(3);
    harness.controller.cancelOneShot(3);

    expect(harness.lifecycle).toEqual([
      { generation: 3, phase: "started" },
      { generation: 3, phase: "cancelled" },
    ]);
    expect(harness.controller.snapshot.motion).toBe("breathing_idle");
  });

  it("retains an explicit cancellation threshold for delayed generations", async () => {
    const harness = lifecycleHarness();
    await harness.controller.initialize("female");

    harness.controller.cancelOneShot(8);
    harness.controller.requestOneShot("acknowledging", 7, harness.notify);
    harness.controller.requestOneShot("acknowledging", 7, harness.notify);
    harness.controller.requestOneShot("fist_pump", 9, harness.notify);

    expect(harness.lifecycle).toEqual([
      { generation: 7, phase: "cancelled" },
      { generation: 9, phase: "started" },
    ]);
    expect(harness.controller.snapshot.motion).toBe("fist_pump");
  });

  it.each(["pending", "active"] as const)(
    "cancels a %s one-shot when an avatar replacement is applied",
    async (state) => {
      const harness = lifecycleHarness();
      await harness.controller.initialize("female");

      harness.controller.requestOneShot("acknowledging", 1, harness.notify);
      if (state === "pending") {
        harness.controller.update(0.125);
        harness.controller.requestOneShot("fist_pump", 2, harness.notify);
      }
      await harness.controller.switchAvatar("male");

      expect(harness.lifecycle.at(-1)).toEqual({
        generation: state === "pending" ? 2 : 1,
        phase: "cancelled",
      });
      expect(harness.lifecycle.filter(({ phase }) => phase === "cancelled"))
        .toHaveLength(state === "pending" ? 2 : 1);
      expect(harness.controller.snapshot).toMatchObject({
        avatar: "male",
        motion: "breathing_idle",
      });
    },
  );

  it("rejects a one-shot requested reentrantly from avatar-replacement cancellation", async () => {
    const harness = lifecycleHarness();
    await harness.controller.initialize("female");
    const lifecycle: OneShotLifecycleEvent[] = [];
    const notify = (event: OneShotLifecycleEvent): void => {
      lifecycle.push(event);
      if (event.generation === 1 && event.phase === "cancelled") {
        harness.controller.requestOneShot("fist_pump", 2, notify);
      }
    };

    harness.controller.requestOneShot("acknowledging", 1, notify);
    await harness.controller.switchAvatar("male");

    expect(lifecycle).toEqual([
      { generation: 1, phase: "started" },
      { generation: 1, phase: "cancelled" },
      { generation: 2, phase: "cancelled" },
    ]);
    harness.controller.cancelOneShot(2);
    harness.controller.dispose();
    expect(lifecycle).toHaveLength(3);
  });

  it.each(["pending", "active"] as const)(
    "cancels a %s one-shot when the controller is disposed",
    async (state) => {
      const harness = lifecycleHarness();
      await harness.controller.initialize("female");

      harness.controller.requestOneShot("acknowledging", 1, harness.notify);
      if (state === "pending") {
        harness.controller.update(0.125);
        harness.controller.requestOneShot("fist_pump", 2, harness.notify);
      }
      harness.controller.dispose();

      expect(harness.lifecycle.at(-1)).toEqual({
        generation: state === "pending" ? 2 : 1,
        phase: "cancelled",
      });
      expect(harness.lifecycle.filter(({ phase }) => phase === "cancelled"))
        .toHaveLength(state === "pending" ? 2 : 1);
    },
  );

  it("ignores stale mixer completion after cancellation and overlapping teardown", async () => {
    const harness = lifecycleHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const action = mixer.existingAction(harness.clips.get("acknowledging")!)!;

    harness.controller.requestOneShot("acknowledging", 4, harness.notify);
    harness.controller.cancelOneShot(4);
    mixer.dispatchEvent({ type: "finished", action, direction: 1 });
    await harness.controller.switchAvatar("male");
    harness.controller.dispose();

    expect(harness.lifecycle).toEqual([
      { generation: 4, phase: "started" },
      { generation: 4, phase: "cancelled" },
    ]);
  });

  it("isolates lifecycle listener failures from playback and deterministic disposal", async () => {
    const harness = lifecycleHarness();
    await harness.controller.initialize("female");

    expect(() => harness.controller.requestOneShot(
      "acknowledging",
      1,
      () => {
        throw new Error("listener failed");
      },
    )).not.toThrow();
    expect(() => harness.controller.dispose()).not.toThrow();
    expect(harness.scene.children).toEqual([]);
    expect(harness.disposed).toEqual([harness.avatars.female]);
  });

  it("rejects a persistent asset requested through the one-shot interface", async () => {
    const harness = lifecycleHarness();
    await harness.controller.initialize("female");

    harness.controller.requestOneShot("breathing_idle", 9, harness.notify);

    expect(harness.lifecycle).toEqual([
      { generation: 9, phase: "cancelled" },
    ]);
    expect(harness.controller.snapshot.motion).toBe("breathing_idle");
  });

  it("keeps persistent replacement independent from an active one-shot lifecycle", async () => {
    const harness = lifecycleHarness();
    harness.durations.set("acknowledging", 0.5);
    await harness.controller.initialize("female");

    harness.controller.requestOneShot("acknowledging", 5, harness.notify);
    harness.controller.requestPersistentMotion("breathing_idle");

    expect(harness.lifecycle).toEqual([
      { generation: 5, phase: "started" },
    ]);
    harness.controller.update(0.55);
    expect(harness.lifecycle.at(-1)).toEqual({
      generation: 5,
      phase: "finished",
    });
  });
});
