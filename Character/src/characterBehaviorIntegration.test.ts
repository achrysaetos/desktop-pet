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
  it("cancels a context-invalidated one-shot before starting current semantic work", async () => {
    const vrm = {
      scene: new Group(),
      update: vi.fn(),
    } as unknown as VRM;
    const durations = new Map<MotionId, number>([
      ["hand_raising", 0.6],
      ["head_shake", 0.5],
    ]);
    const transitionStarts: MotionId[] = [];
    const controller = new AnimationController({
      scene: new Scene(),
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
      cancelReaction: () => controller.cancelOneShot(),
      playReaction: (id, lifecycle) => controller.requestMotion(id, lifecycle),
    };
    const director = new BehaviorDirector(
      new VrmBehaviorApplicator(motionPort),
      {
        clock: { nowMilliseconds: () => 0 },
        random: () => 0,
      },
    );
    director.setSnapshot(snapshot(1n));
    director.dispatchEvent(event(1n, "requestArrived"));
    controller.update(0.1);

    director.setSnapshot(snapshot(2n, {
      contextEpoch: 2n,
    }));
    director.dispatchEvent(event(2n, "turnFailed", 2n));
    expect(transitionStarts).toEqual(["hand_raising", "standing_idle"]);

    controller.update(0.25);
    expect(controller.snapshot.motion).toBe("head_shake");
    controller.update(0.25);
    controller.update(0.3);

    expect(director.hasActiveReaction).toBe(false);
    expect(transitionStarts).toEqual([
      "hand_raising",
      "standing_idle",
      "head_shake",
      "standing_idle",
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
    contextEpoch: 1n,
    mode: "ready",
    isStreaming: false,
    hasActiveTool: false,
    reducedMotion: false,
    renderPolicy: "active",
    avatar: "female",
    scale: "medium",
    dancing: false,
    ...overrides,
  };
}

function event(
  sequence: bigint,
  kind: "requestArrived" | "turnFailed",
  contextEpoch = 1n,
): CharacterEvent {
  return {
    protocolVersion: 3,
    sequence,
    contextEpoch,
    kind,
  };
}
