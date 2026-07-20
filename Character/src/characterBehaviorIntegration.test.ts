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
import { BehaviorDirector } from "./behaviorDirector";
import { MOTIONS, type MotionId } from "./catalog";
import type { CharacterEvent, CharacterSnapshot } from "./protocol";
import {
  VrmBehaviorApplicator,
  type BehaviorMotionPort,
} from "./vrmBehaviorApplicator";

describe("character behavior integration", () => {
  it("cancels a fading generation before the latest reaction actually starts", async () => {
    const vrm = {
      scene: new Group(),
      update: vi.fn(),
    } as unknown as VRM;
    const durations = new Map<MotionId, number>([
      ["acknowledging", 0.6],
      ["thoughtful_head_shake", 0.5],
    ]);
    const transitionStarts: MotionId[] = [];
    const controller = new AnimationController({
      scene: new Scene(),
      motionDefinitions: MOTIONS,
      assets: {
        loadAvatar: vi.fn(async () => vrm),
        loadMotions: vi.fn(async () => new Map(
          MOTIONS.map(({ id }) => [id, new VRMAnimation()] as const),
        )),
      },
      adapters: {
        prepareVrm: vi.fn(),
        createMixer: (root) => new AnimationMixer(root),
        createClip: (id) => new AnimationClip(id, durations.get(id) ?? 10, [
          new NumberKeyframeTrack(
            ".position[x]",
            [0, durations.get(id) ?? 10],
            [0, 1],
          ),
        ]),
        disposeVrm: vi.fn(),
      },
      onTransitionStarted: (id) => transitionStarts.push(id),
    });
    await controller.initialize("female");

    const motionPort: BehaviorMotionPort = {
      cancelReaction: (generation) => controller.cancelOneShot(generation),
      playReaction: (id, generation, completion) => {
        controller.requestOneShot(id, generation, ({ phase }) => {
          if (phase === "finished") {
            completion();
          }
        });
      },
      requestMotion: (id) => controller.requestPersistentMotion(id),
    };
    const completed: bigint[] = [];
    const director = new BehaviorDirector(
      new VrmBehaviorApplicator(motionPort),
      (sequence) => completed.push(sequence),
    );
    director.setSnapshot(snapshot(1n));
    director.dispatchEvent(event(1n, "requestArrived"));
    controller.update(0.1);

    director.setSnapshot(snapshot(2n, {
      isStreaming: true,
      mode: "working",
    }));
    director.dispatchEvent(event(2n, "requestArrived"));
    director.dispatchEvent(event(3n, "turnFailed"));
    expect(transitionStarts).toEqual(["acknowledging", "breathing_idle"]);

    controller.update(0.25);
    expect(completed).toEqual([]);
    expect(transitionStarts).toEqual(["acknowledging", "breathing_idle", "acknowledging"]);

    controller.update(0.61);

    expect(completed).toEqual([2n]);
    expect(controller.snapshot.motion).toBe("breathing_idle");
    expect(director.hasActiveReaction).toBe(true);
    expect(transitionStarts).toEqual([
      "acknowledging",
      "breathing_idle",
      "acknowledging",
      "breathing_idle",
    ]);

    controller.update(0.25);
    expect(controller.snapshot.motion).toBe("thoughtful_head_shake");
    controller.update(0.5);

    expect(completed).toEqual([2n, 3n]);
    expect(director.hasActiveReaction).toBe(false);
    expect(transitionStarts).toEqual([
      "acknowledging",
      "breathing_idle",
      "acknowledging",
      "breathing_idle",
      "thoughtful_head_shake",
      "breathing_idle",
    ]);
  });
});

function snapshot(
  revision: bigint,
  overrides: Partial<CharacterSnapshot> = {},
): CharacterSnapshot {
  return {
    protocolVersion: 3,
    revision,
    contextEpoch: 0n,
    mode: "ready",
    isStreaming: false,
    hasActiveTool: false,
    reducedMotion: false,
    renderPolicy: "active",
    avatar: "female",
    scale: "medium",
    panelTarget: null,
    dancing: false,
    ...overrides,
  };
}

function event(
  sequence: bigint,
  kind: "requestArrived" | "turnFailed",
): CharacterEvent {
  return {
    protocolVersion: 3,
    sequence,
    contextEpoch: 0n,
    occurredAtMilliseconds: 1_000n,
    importance: kind === "turnFailed" ? "critical" : "normal",
    kind,
  };
}
