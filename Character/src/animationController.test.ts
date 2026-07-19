import {
  AnimationClip,
  AnimationMixer,
  Group,
  LoopOnce,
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
import {
  MOTIONS,
  motionDefinition,
  type AvatarId,
  type MotionId,
} from "./catalog";
import type { MotionLoadStatus } from "./assetRepository";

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
  const statuses = new Map<MotionId, MotionLoadStatus>();
  const loadBootstrap = vi.fn(async () => undefined);
  const loadMotion = vi.fn(async (id: MotionId) => {
    statuses.set(id, "loaded");
    return motions.get(id) ?? null;
  });
  const motionStatus = vi.fn(
    (id: MotionId): MotionLoadStatus => statuses.get(id) ?? "unrequested",
  );
  const loadAvatar = vi.fn(async (id: AvatarId) => avatars[id]);
  const assets: AnimationAssets = {
    loadBootstrap,
    loadMotion,
    motionStatus,
    loadAvatar,
  };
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
    loadBootstrap,
    loadMotion,
    mixers,
    motions,
    scene,
    snapshots,
    transitionStarts,
  };
}

describe("AnimationController", () => {
  it("creates the bootstrap idle action lazily and preserves playback when an optional motion is unavailable", async () => {
    const harness = createHarness();

    await expect(harness.controller.initialize("female")).resolves.toBe(
      "applied",
    );

    expect(harness.loadBootstrap).toHaveBeenCalledOnce();
    expect(harness.assets.loadAvatar).toHaveBeenCalledWith("female");
    expect(harness.createdClips.map(({ id }) => id)).toEqual([
      "standing_idle",
    ]);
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

    await expect(
      harness.controller.requestMotion("v2_thinking"),
    ).resolves.toBe("started");
    expect(harness.createdClips.map(({ id }) => id)).toEqual([
      "standing_idle",
      "v2_thinking",
    ]);

    harness.loadMotion.mockResolvedValueOnce(null);
    await expect(harness.controller.requestMotion("dance_a")).resolves.toBe(
      "unavailable",
    );
    expect(harness.controller.snapshot.motion).toBe("v2_thinking");
  });

  it("rebuilds clips for an accepted avatar without reloading motions", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");

    await expect(harness.controller.switchAvatar("male")).resolves.toBe(
      "applied",
    );

    expect(harness.loadBootstrap).toHaveBeenCalledOnce();
    expect(harness.assets.loadAvatar).toHaveBeenNthCalledWith(2, "male");
    expect(harness.createdClips).toHaveLength(2);
    expect(harness.createdClips[1]?.vrm).toBe(harness.avatars.male);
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
    expect(harness.createdClips).toHaveLength(1);
    expect(harness.disposed).toEqual([harness.avatars.male]);
    expect(harness.scene.children).toEqual([harness.avatars.female.scene]);
    expect(harness.controller.snapshot).toMatchObject({
      avatar: "female",
      requestedAvatar: null,
      loading: false,
      error: null,
    });
  });

  it("does not attach a motion whose load finishes after avatar replacement", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const pendingThinking = deferred<VRMAnimation | null>();
    harness.loadMotion.mockImplementation(async (id) =>
      id === "v2_thinking" ? pendingThinking.promise : harness.motions.get(id) ?? null,
    );

    const stale = harness.controller.requestMotion("v2_thinking");
    await harness.controller.switchAvatar("male");
    pendingThinking.resolve(harness.motions.get("v2_thinking")!);

    await expect(stale).resolves.toBe("superseded");
    expect(harness.createdClips.map(({ id, vrm }) => [id, vrm])).toEqual([
      ["standing_idle", harness.avatars.female],
      ["standing_idle", harness.avatars.male],
    ]);
    expect(harness.controller.snapshot.motion).toBe("standing_idle");
  });

  it("does not attach or complete a motion whose load finishes after disposal", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const pendingThinking = deferred<VRMAnimation | null>();
    const completion = vi.fn();
    harness.loadMotion.mockImplementation(async (id) =>
      id === "v2_thinking" ? pendingThinking.promise : harness.motions.get(id) ?? null,
    );

    const stale = harness.controller.requestMotion("v2_thinking", completion);
    harness.controller.dispose();
    pendingThinking.resolve(harness.motions.get("v2_thinking")!);

    await expect(stale).resolves.toBe("superseded");
    expect(
      harness.createdClips.filter(({ id }) => id === "v2_thinking"),
    ).toHaveLength(0);
    expect(completion).not.toHaveBeenCalled();
    expect(harness.scene.children).toEqual([]);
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

    await harness.controller.requestMotion("arms_dance");
    const arms_dance = mixer.existingAction(harness.clips.get("arms_dance")!)!;
    harness.controller.update(0.175);

    expect(harness.controller.snapshot.motion).toBe("arms_dance");
    expect(pose.isRunning()).toBe(true);
    expect(arms_dance.isRunning()).toBe(true);
    expect(pose.getEffectiveWeight()).toBeCloseTo(0.5, 5);
    expect(arms_dance.getEffectiveWeight()).toBeCloseTo(0.5, 5);
    expect(arms_dance.clampWhenFinished).toBe(true);
    expect(harness.avatars.female.update).toHaveBeenCalledWith(0.175);

    harness.controller.update(0.175);

    expect(pose.isRunning()).toBe(false);
    expect(arms_dance.isRunning()).toBe(true);
    expect(arms_dance.getEffectiveWeight()).toBeCloseTo(1, 5);
  });

  it("serializes rapid requests and keeps only the latest pending motion", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    await harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.175);
    await harness.controller.requestMotion("talking");
    await harness.controller.requestMotion("snake_dance");
    harness.controller.update(0.175);

    const pose = mixer.existingAction(harness.clips.get("standing_idle")!)!;
    const arms_dance = mixer.existingAction(harness.clips.get("arms_dance")!)!;
    const talking = mixer.existingAction(harness.clips.get("talking")!)!;
    const snake_dance = mixer.existingAction(harness.clips.get("snake_dance")!)!;
    expect(harness.controller.snapshot.motion).toBe("snake_dance");
    expect(pose.isRunning()).toBe(false);
    expect(arms_dance.isRunning()).toBe(true);
    expect(talking.isRunning()).toBe(false);
    expect(snake_dance.isRunning()).toBe(true);

    harness.controller.update(0.35);

    expect(arms_dance.isRunning()).toBe(false);
    expect(talking.isRunning()).toBe(false);
    expect(snake_dance.isRunning()).toBe(true);
  });

  it("notifies when a queued transition actually starts", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");

    await harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.175);
    await harness.controller.requestMotion("snake_dance");

    expect(harness.transitionStarts).toEqual(["arms_dance"]);
    harness.controller.update(0.175);
    expect(harness.transitionStarts).toEqual(["arms_dance", "snake_dance"]);
  });

  it("coalesces a duplicate request for the active one-shot", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    await harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.35);
    harness.controller.update(1);
    const arms_dance = mixer.existingAction(harness.clips.get("arms_dance")!)!;
    const timeBeforeDuplicate = arms_dance.time;

    await harness.controller.requestMotion("arms_dance");

    expect(arms_dance.time).toBe(timeBeforeDuplicate);
    expect(harness.controller.snapshot.motion).toBe("arms_dance");
  });

  it("returns a completed one-shot to the previous persistent motion", async () => {
    const harness = createHarness();
    harness.durations.set("arms_dance", 0.5);
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const pose = mixer.existingAction(harness.clips.get("standing_idle")!)!;

    await harness.controller.requestMotion("arms_dance");
    const arms_dance = mixer.existingAction(harness.clips.get("arms_dance")!)!;
    harness.controller.update(0.35);
    harness.controller.update(0.3);

    expect(harness.controller.snapshot.motion).toBe("standing_idle");
    expect(arms_dance.paused).toBe(true);
    expect(arms_dance.isScheduled()).toBe(true);
    expect(pose.isRunning()).toBe(true);

    harness.controller.update(0.35);

    expect(arms_dance.isRunning()).toBe(false);
    expect(pose.isRunning()).toBe(true);
  });

  it("notifies when a completed one-shot starts its return crossfade", async () => {
    const harness = createHarness();
    harness.durations.set("arms_dance", 0.5);
    await harness.controller.initialize("female");

    await harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.35);
    harness.controller.update(0.3);

    expect(harness.transitionStarts).toEqual(["arms_dance", "standing_idle"]);
  });

  it("ignores a finished event from a superseded one-shot", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    await harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.35);
    const arms_dance = mixer.existingAction(harness.clips.get("arms_dance")!)!;
    await harness.controller.requestMotion("snake_dance");
    mixer.dispatchEvent({ type: "finished", action: arms_dance, direction: 1 });
    harness.controller.update(0.35);

    expect(harness.controller.snapshot.motion).toBe("snake_dance");
  });

  it("resets a replacement avatar and ignores finished events from its old mixer", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const oldMixer = harness.mixers[0]!;

    await harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.35);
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

    await harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.175);
    await harness.controller.requestMotion("snake_dance");
    await harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.175);
    harness.controller.update(0.3);

    expect(harness.controller.snapshot.motion).toBe("standing_idle");
  });

  it("returns from a one-shot without superseding a newer motion load", async () => {
    const harness = createHarness();
    harness.durations.set("arms_dance", 0.5);
    await harness.controller.initialize("female");
    await harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.35);
    const pendingThinking = deferred<VRMAnimation | null>();
    harness.loadMotion.mockImplementation(async (id) =>
      id === "v2_thinking" ? pendingThinking.promise : harness.motions.get(id) ?? null,
    );

    const latest = harness.controller.requestMotion("v2_thinking");
    harness.controller.update(0.2);
    expect(harness.controller.snapshot.motion).toBe("standing_idle");

    pendingThinking.resolve(harness.motions.get("v2_thinking")!);
    await expect(latest).resolves.toBe("started");
    harness.controller.update(0.35);
    expect(harness.controller.snapshot.motion).toBe("v2_thinking");
  });

  it("serializes an early one-shot return through its active entry fade", async () => {
    const harness = createHarness();
    harness.durations.set("snake_dance", 0.1);
    const completion = vi.fn();
    await harness.controller.initialize("female");
    await harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.35);
    const mixer = harness.mixers[0]!;
    const arms = mixer.existingAction(harness.clips.get("arms_dance")!)!;

    await harness.controller.requestMotion("snake_dance", completion);
    const snake = mixer.existingAction(harness.clips.get("snake_dance")!)!;
    await harness.controller.requestMotion("standing_idle");
    harness.controller.update(0.1);

    expect(harness.controller.snapshot.motion).toBe("snake_dance");
    expect(arms.isRunning()).toBe(true);
    expect(completion).not.toHaveBeenCalled();

    harness.controller.update(0.25);

    expect(harness.controller.snapshot.motion).toBe("standing_idle");
    expect(arms.isRunning()).toBe(false);
    expect(completion).toHaveBeenCalledOnce();

    harness.controller.update(0.35);

    expect(snake.isRunning()).toBe(false);
    expect(
      mixer.existingAction(harness.clips.get("standing_idle")!)!.isRunning(),
    ).toBe(true);
  });

  it("preserves a distinct user-owned pending target when an automatic return arrives", async () => {
    const harness = createHarness();
    harness.durations.set("snake_dance", 0.1);
    const completion = vi.fn();
    await harness.controller.initialize("female");
    await harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.35);
    await harness.controller.requestMotion("snake_dance", completion);
    await harness.controller.requestMotion("talking");

    harness.controller.update(0.1);

    expect(harness.controller.snapshot.motion).toBe("snake_dance");
    expect(completion).not.toHaveBeenCalled();

    harness.controller.update(0.25);

    expect(harness.controller.snapshot.motion).toBe("talking");
    expect(harness.transitionStarts).toEqual([
      "arms_dance",
      "snake_dance",
      "talking",
    ]);
    expect(completion).toHaveBeenCalledOnce();

    harness.controller.update(0.2);
    expect(completion).toHaveBeenCalledOnce();
  });

  it("carries an automatic return callback onto a distinct newer lazy target", async () => {
    const harness = createHarness();
    harness.durations.set("snake_dance", 0.1);
    const completion = vi.fn();
    await harness.controller.initialize("female");
    await harness.controller.requestMotion("arms_dance");
    harness.controller.update(0.35);
    const pendingThinking = deferred<VRMAnimation | null>();
    harness.loadMotion.mockImplementation(async (id) =>
      id === "v2_thinking" ? pendingThinking.promise : harness.motions.get(id) ?? null,
    );
    await harness.controller.requestMotion("snake_dance", completion);
    const latest = harness.controller.requestMotion("v2_thinking");

    harness.controller.update(0.1);
    expect(harness.controller.snapshot.motion).toBe("snake_dance");
    expect(completion).not.toHaveBeenCalled();

    pendingThinking.resolve(harness.motions.get("v2_thinking")!);
    await expect(latest).resolves.toBe("started");
    harness.controller.update(0.25);

    expect(harness.controller.snapshot.motion).toBe("v2_thinking");
    expect(completion).toHaveBeenCalledOnce();

    harness.controller.update(0.2);
    expect(completion).toHaveBeenCalledOnce();
  });

  it.each(MOTIONS.filter(({ role }) => role === "dance").map(({ id }) => id))(
    "plays dance action %s exactly once",
    async (id) => {
      const harness = createHarness();
      await harness.controller.initialize("female");

      await expect(harness.controller.requestMotion(id)).resolves.toBe("started");

      const action = harness.mixers[0]!.existingAction(harness.clips.get(id)!)!;
      expect(action.loop).toBe(LoopOnce);
      expect(action.repetitions).toBe(1);
      expect(action.clampWhenFinished).toBe(true);
    },
  );

  it("uses the larger source fade-out and target fade-in duration", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const source = harness.mixers[0]!.existingAction(
      harness.clips.get("standing_idle")!,
    )!;
    const targetDefinition = motionDefinition("arms_dance");
    const sourceDefinition = motionDefinition("standing_idle");
    const duration = Math.max(
      sourceDefinition.fadeOutMilliseconds,
      targetDefinition.fadeInMilliseconds,
    ) / 1_000;

    await harness.controller.requestMotion("arms_dance");
    harness.controller.update(duration / 2);

    expect(source.getEffectiveWeight()).toBeCloseTo(0.5, 5);
    expect(
      harness.mixers[0]!.existingAction(harness.clips.get("arms_dance")!)!
        .getEffectiveWeight(),
    ).toBeCloseTo(0.5, 5);
  });

  it("reuses a lazily created clip for repeated motion IDs", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");

    await harness.controller.requestMotion("v2_thinking");
    await harness.controller.requestMotion("v2_thinking");

    expect(
      harness.createdClips.filter(({ id }) => id === "v2_thinking"),
    ).toHaveLength(1);
  });

  it("transfers completion ownership when the running one-shot is requested again", async () => {
    const harness = createHarness();
    harness.durations.set("v2_thinking", 0.6);
    const obsoleteCompletion = vi.fn();
    const currentCompletion = vi.fn();
    await harness.controller.initialize("female");

    await harness.controller.requestMotion("v2_thinking", obsoleteCompletion);
    harness.controller.update(0.25);
    const action = harness.mixers[0]!.existingAction(
      harness.clips.get("v2_thinking")!,
    )!;
    const playbackTime = action.time;

    await expect(
      harness.controller.requestMotion("v2_thinking", currentCompletion),
    ).resolves.toBe("started");

    expect(action.time).toBe(playbackTime);
    harness.controller.update(0.4);

    expect(obsoleteCompletion).not.toHaveBeenCalled();
    expect(currentCompletion).toHaveBeenCalledOnce();
    expect(harness.controller.snapshot.motion).toBe("standing_idle");
  });

  it("gives concurrent same-ID lazy requests to the latest owner and creates one action", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const pendingThinking = deferred<VRMAnimation | null>();
    harness.loadMotion.mockImplementation(async (id) =>
      id === "v2_thinking" ? pendingThinking.promise : harness.motions.get(id) ?? null,
    );
    const mixer = harness.mixers[0]!;
    const clipAction = vi.spyOn(mixer, "clipAction");

    const first = harness.controller.requestMotion("v2_thinking");
    const latest = harness.controller.requestMotion("v2_thinking");
    pendingThinking.resolve(harness.motions.get("v2_thinking")!);

    await expect(first).resolves.toBe("superseded");
    await expect(latest).resolves.toBe("started");
    expect(
      harness.createdClips.filter(({ id }) => id === "v2_thinking"),
    ).toHaveLength(1);
    expect(clipAction).toHaveBeenCalledOnce();
    expect(
      mixer.existingAction(harness.clips.get("v2_thinking")!),
    ).not.toBeNull();
  });

  it("stops, uncaches, removes, and disposes its active avatar exactly once", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const stopAllAction = vi.spyOn(mixer, "stopAllAction");
    const uncacheRoot = vi.spyOn(mixer, "uncacheRoot");
    const uncacheClip = vi.spyOn(mixer, "uncacheClip");
    const removeEventListener = vi.spyOn(mixer, "removeEventListener");

    await harness.controller.requestMotion("v2_thinking");

    harness.controller.dispose();
    harness.controller.dispose();

    expect(stopAllAction).toHaveBeenCalledOnce();
    expect(uncacheRoot).toHaveBeenCalledOnce();
    expect(uncacheRoot).toHaveBeenCalledWith(harness.avatars.female.scene);
    expect(uncacheClip.mock.calls.map(([clip]) => clip.name)).toEqual([
      "standing_idle",
      "v2_thinking",
    ]);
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
