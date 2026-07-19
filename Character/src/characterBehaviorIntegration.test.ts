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

import { AnimationController } from "./animationController";
import { AttentionController } from "./attentionController";
import { BEHAVIOR_DEFINITIONS } from "./behaviorDefinitions";
import { BehaviorDirector, type BehaviorClock } from "./behaviorDirector";
import { type MotionId } from "./catalog";
import type { CharacterSnapshot } from "./protocol";
import { SeededBehaviorRandom } from "./seededRandom";
import {
  VrmBehaviorApplicator,
  type BehaviorMotionPort,
} from "./vrmBehaviorApplicator";

const temperament = {
  vitality: 0.41,
  curiosity: 0.47,
  sociability: 0.53,
  expressiveness: 0.59,
  seed: 7n,
} as const;

describe("character behavior integration", () => {
  it("keeps semantic selection in the director and full-body ownership in the async controller", async () => {
    const vrm = { scene: new Group(), update: vi.fn() } as unknown as VRM;
    const transitionStarts: MotionId[] = [];
    const controller = new AnimationController({
      scene: new Scene(),
      assets: {
        loadAvatar: vi.fn(async () => vrm),
        loadBootstrap: vi.fn(async () => undefined),
        loadMotion: vi.fn(async () => new VRMAnimation()),
        motionStatus: vi.fn((): "loaded" => "loaded"),
      },
      adapters: {
        prepareVrm: vi.fn(),
        createMixer: (root) => new AnimationMixer(root),
        createClip: (id) => new AnimationClip(id, id === "standing_idle" ? 10 : 0.5, [
          new NumberKeyframeTrack(".position[x]", [0, 0.5], [0, 1]),
        ]),
        disposeVrm: vi.fn(),
      },
      onTransitionStarted: (id) => transitionStarts.push(id),
    });
    await controller.initialize("female");

    const motionPort: BehaviorMotionPort = {
      cancelFullBody: vi.fn(),
      requestMotion: (id, completion) => controller.requestMotion(id, completion),
    };
    const clock: BehaviorClock & { now: number } = {
      now: 0,
      nowMilliseconds() { return this.now; },
    };
    const completed: bigint[] = [];
    const director = new BehaviorDirector(
      new VrmBehaviorApplicator(motionPort),
      new AttentionController(),
      {
        clock,
        random: new SeededBehaviorRandom(7n),
        definitions: BEHAVIOR_DEFINITIONS.filter(({ id }) =>
          id === "quietPresence" || id === "acknowledge"),
        isMotionAvailable: () => true,
      },
      (sequence) => completed.push(sequence),
    );
    director.setSnapshot(snapshot(1n));
    director.dispatchEvent({
      protocolVersion: 3,
      sequence: 1n,
      importance: "normal",
      kind: "turnCompleted",
      completion: "standard",
    });

    expect(transitionStarts).toEqual([]);
    clock.now += 350;
    director.tick(0.35, { blinkWeight: 0, vowelWeight: 0 });
    await vi.waitFor(() => expect(transitionStarts.length).toBe(1));
    expect(transitionStarts[0]).not.toBe("standing_idle");

    controller.update(0.25);
    controller.update(0.4);
    await vi.waitFor(() => expect(completed).toEqual([1n]));
    expect(controller.snapshot.motion).toBe("standing_idle");
    expect(director.hasActiveReaction).toBe(true);
  });

  it("settles an event when the playback adapter rejects instead of wedging perform", async () => {
    const motionPort: BehaviorMotionPort = {
      cancelFullBody: vi.fn(),
      requestMotion: vi.fn(async () => {
        throw new Error("adapter rejected");
      }),
    };
    const clock: BehaviorClock & { now: number } = {
      now: 0,
      nowMilliseconds() { return this.now; },
    };
    const completed: bigint[] = [];
    const director = new BehaviorDirector(
      new VrmBehaviorApplicator(motionPort),
      new AttentionController(),
      {
        clock,
        random: new SeededBehaviorRandom(7n),
        definitions: BEHAVIOR_DEFINITIONS.filter(({ id }) =>
          id === "quietPresence" || id === "acknowledge"),
        isMotionAvailable: () => true,
      },
      (sequence) => completed.push(sequence),
    );
    director.setSnapshot(snapshot(1n));
    director.dispatchEvent({
      protocolVersion: 3,
      sequence: 1n,
      importance: "normal",
      kind: "turnCompleted",
      completion: "standard",
    });

    clock.now += 350;
    director.tick(0.35, { blinkWeight: 0, vowelWeight: 0 });

    await vi.waitFor(() => expect(completed).toEqual([1n]));
    expect(director.readDebugState().activeBehavior).toBe("quietPresence");
    expect(motionPort.requestMotion).toHaveBeenCalledTimes(6);
  });
});

function snapshot(revision: bigint): CharacterSnapshot {
  return {
    protocolVersion: 3,
    revision,
    mode: "ready",
    isStreaming: false,
    hasActiveTool: false,
    reducedMotion: false,
    renderPolicy: "active",
    avatar: "female",
    scale: "medium",
    panelSide: null,
    dancing: false,
    temperament,
  };
}
