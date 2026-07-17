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
  type ControllerSnapshot,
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

function syntheticClip(
  id: MotionId,
  duration = 10,
  loopDiscontinuity = false,
): AnimationClip {
  const looping = id === "standing_idle" || id === "talking";
  return new AnimationClip(id, duration, [
    new NumberKeyframeTrack(
      ".position[x]",
      [0, duration],
      [0, looping && !loopDiscontinuity ? 0 : 1],
    ),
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
  const discontinuousLoops = new Set<AvatarId>();
  const createdClips: Array<{
    id: MotionId;
    clip: AnimationClip;
    vrm: VRM;
  }> = [];
  const disposed: VRM[] = [];
  const prepareVrm = vi.fn((_vrm: VRM) => undefined);
  const adapters: PlaybackAdapters = {
    prepareVrm,
    createMixer(root) {
      const mixer = new AnimationMixer(root);
      mixers.push(mixer);
      return mixer;
    },
    createClip: vi.fn((id, _animation, vrm) => {
      const clip = syntheticClip(
        id,
        durations.get(id) ?? 10,
        id === "talking" &&
          discontinuousLoops.has(vrm.scene.name as AvatarId),
      );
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
  const proceduralUpdate = vi.fn((_vrm: VRM, _delta: number) => undefined);
  const motionCompleted = vi.fn((_id: MotionId) => undefined);
  const options = {
    scene,
    assets,
    adapters,
    onStateChange: (snapshot: ControllerSnapshot) => snapshots.push(snapshot),
    onAvatarCommitted: (vrm: VRM) => committed.push(vrm),
    onProceduralUpdate: proceduralUpdate,
    onOneShotCompleted: motionCompleted,
  };
  const controller = new AnimationController(options);

  return {
    adapters,
    assets,
    avatars,
    clips,
    committed,
    controller,
    createdClips,
    disposed,
    discontinuousLoops,
    durations,
    loadAvatar,
    loadMotions,
    mixers,
    motions,
    motionCompleted,
    prepareVrm,
    proceduralUpdate,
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
    expect(harness.prepareVrm).toHaveBeenCalledWith(harness.avatars.female);
    expect(harness.clips.size).toBe(6);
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
    expect(harness.createdClips).toHaveLength(12);
    expect(harness.createdClips.slice(6).map(({ vrm }) => vrm)).toEqual(
      Array(6).fill(harness.avatars.male),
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
    expect(harness.createdClips).toHaveLength(6);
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

  it("disposes an off-scene candidate when runtime preparation fails", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    harness.prepareVrm.mockImplementationOnce(() => {
      throw new Error("unsupported avatar resources");
    });

    await expect(harness.controller.switchAvatar("male")).rejects.toThrow(
      "unsupported avatar resources",
    );

    expect(harness.scene.children).toEqual([harness.avatars.female.scene]);
    expect(harness.disposed).toEqual([harness.avatars.male]);
    expect(harness.controller.snapshot).toMatchObject({
      avatar: "female",
      requestedAvatar: null,
      motion: "standing_idle",
      loading: false,
      error: "unsupported avatar resources",
    });
  });

  it("rejects a candidate with a discontinuous authored loop seam", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    harness.discontinuousLoops.add("male");

    await expect(harness.controller.switchAvatar("male")).rejects.toThrow(
      /talking loop seam/,
    );

    expect(harness.scene.children).toEqual([harness.avatars.female.scene]);
    expect(harness.disposed).toEqual([harness.avatars.male]);
    expect(harness.controller.snapshot.avatar).toBe("female");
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

    harness.controller.requestMotion("arms_hip_hop_dance");
    const arms_hip_hop_dance = mixer.existingAction(harness.clips.get("arms_hip_hop_dance")!)!;
    harness.controller.update(0.125);

    expect(harness.controller.snapshot.motion).toBe("arms_hip_hop_dance");
    expect(pose.isRunning()).toBe(true);
    expect(arms_hip_hop_dance.isRunning()).toBe(true);
    expect(pose.getEffectiveWeight()).toBeCloseTo(0.5, 5);
    expect(arms_hip_hop_dance.getEffectiveWeight()).toBeCloseTo(0.5, 5);
    expect(arms_hip_hop_dance.clampWhenFinished).toBe(true);
    expect(harness.avatars.female.update).toHaveBeenCalledWith(0.125);

    harness.controller.update(0.125);

    expect(pose.isRunning()).toBe(false);
    expect(arms_hip_hop_dance.isRunning()).toBe(true);
    expect(arms_hip_hop_dance.getEffectiveWeight()).toBeCloseTo(1, 5);
  });

  it("updates mixer, procedural overlays, then the VRM in order", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const order: string[] = [];
    vi.spyOn(harness.mixers[0]!, "update").mockImplementation(() => {
      order.push("mixer");
      return harness.mixers[0]!;
    });
    harness.proceduralUpdate.mockImplementation(() => {
      order.push("procedural");
    });
    vi.mocked(harness.avatars.female.update).mockImplementation(() => {
      order.push("vrm");
    });

    harness.controller.update(0.1);

    expect(order).toEqual(["mixer", "procedural", "vrm"]);
  });

  it("keeps the explicit talking role looping until intent changes", async () => {
    const harness = createHarness();
    harness.durations.set("talking", 0.5);
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("talking");
    harness.controller.update(0.25);
    harness.controller.update(1);

    const talking = mixer.existingAction(harness.clips.get("talking")!)!;
    expect(harness.controller.snapshot.motion).toBe("talking");
    expect(talking.clampWhenFinished).toBe(false);
    expect(talking.isRunning()).toBe(true);
  });

  it("serializes rapid requests and keeps only the latest pending motion", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("arms_hip_hop_dance");
    harness.controller.update(0.125);
    harness.controller.requestMotion("talking");
    harness.controller.requestMotion("snake_hip_hop_dance");
    harness.controller.update(0.125);

    const pose = mixer.existingAction(harness.clips.get("standing_idle")!)!;
    const arms_hip_hop_dance = mixer.existingAction(harness.clips.get("arms_hip_hop_dance")!)!;
    const talking = mixer.existingAction(harness.clips.get("talking")!)!;
    const snake_hip_hop_dance = mixer.existingAction(harness.clips.get("snake_hip_hop_dance")!)!;
    expect(harness.controller.snapshot.motion).toBe("snake_hip_hop_dance");
    expect(pose.isRunning()).toBe(false);
    expect(arms_hip_hop_dance.isRunning()).toBe(true);
    expect(talking.isRunning()).toBe(false);
    expect(snake_hip_hop_dance.isRunning()).toBe(true);

    harness.controller.update(0.25);

    expect(arms_hip_hop_dance.isRunning()).toBe(false);
    expect(talking.isRunning()).toBe(false);
    expect(snake_hip_hop_dance.isRunning()).toBe(true);
  });

  it("replaces an in-flight reaction without queuing behind its fade", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    harness.controller.requestMotion("arms_hip_hop_dance");
    harness.controller.update(0.125);
    const controller = harness.controller as AnimationController & {
      replaceMotion?: (id: MotionId) => void;
    };

    expect(controller.replaceMotion).toBeTypeOf("function");
    controller.replaceMotion?.("thoughtful_head_shake");

    expect(harness.controller.snapshot.motion).toBe(
      "thoughtful_head_shake",
    );
    harness.controller.update(0.25);
    const mixer = harness.mixers[0]!;
    expect(
      mixer.existingAction(harness.clips.get("arms_hip_hop_dance")!)
        ?.isRunning(),
    ).toBe(false);
    expect(
      mixer.existingAction(harness.clips.get("thoughtful_head_shake")!)
        ?.isRunning(),
    ).toBe(true);
  });

  it("coalesces a duplicate request for the active one-shot", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("arms_hip_hop_dance");
    harness.controller.update(0.25);
    harness.controller.update(1);
    const arms_hip_hop_dance = mixer.existingAction(harness.clips.get("arms_hip_hop_dance")!)!;
    const timeBeforeDuplicate = arms_hip_hop_dance.time;

    harness.controller.requestMotion("arms_hip_hop_dance");

    expect(arms_hip_hop_dance.time).toBe(timeBeforeDuplicate);
    expect(harness.controller.snapshot.motion).toBe("arms_hip_hop_dance");
  });

  it("returns a completed one-shot to the previous persistent motion", async () => {
    const harness = createHarness();
    harness.durations.set("arms_hip_hop_dance", 0.5);
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;
    const pose = mixer.existingAction(harness.clips.get("standing_idle")!)!;
    const arms_hip_hop_dance = mixer.existingAction(harness.clips.get("arms_hip_hop_dance")!)!;

    harness.controller.requestMotion("arms_hip_hop_dance");
    harness.controller.update(0.25);
    harness.controller.update(0.3);

    expect(harness.controller.snapshot.motion).toBe("standing_idle");
    expect(harness.motionCompleted).toHaveBeenCalledWith(
      "arms_hip_hop_dance",
    );
    expect(arms_hip_hop_dance.paused).toBe(true);
    expect(arms_hip_hop_dance.isScheduled()).toBe(true);
    expect(pose.isRunning()).toBe(true);

    harness.controller.update(0.25);

    expect(arms_hip_hop_dance.isRunning()).toBe(false);
    expect(pose.isRunning()).toBe(true);
  });

  it("ignores a finished event from a superseded one-shot", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const mixer = harness.mixers[0]!;

    harness.controller.requestMotion("arms_hip_hop_dance");
    harness.controller.update(0.25);
    const arms_hip_hop_dance = mixer.existingAction(harness.clips.get("arms_hip_hop_dance")!)!;
    harness.controller.requestMotion("snake_hip_hop_dance");
    mixer.dispatchEvent({ type: "finished", action: arms_hip_hop_dance, direction: 1 });
    harness.controller.update(0.25);

    expect(harness.controller.snapshot.motion).toBe("snake_hip_hop_dance");
  });

  it("resets a replacement avatar and ignores finished events from its old mixer", async () => {
    const harness = createHarness();
    await harness.controller.initialize("female");
    const oldMixer = harness.mixers[0]!;

    harness.controller.requestMotion("arms_hip_hop_dance");
    harness.controller.update(0.25);
    const oldGreeting = oldMixer.existingAction(
      harness.clips.get("arms_hip_hop_dance")!,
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
    harness.durations.set("arms_hip_hop_dance", 0.5);
    await harness.controller.initialize("female");

    harness.controller.requestMotion("arms_hip_hop_dance");
    harness.controller.update(0.125);
    harness.controller.requestMotion("snake_hip_hop_dance");
    harness.controller.requestMotion("arms_hip_hop_dance");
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
