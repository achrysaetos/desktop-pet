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
  it("preempts Hand Raising after its protected start and completes the terminal settle", async () => {
    const vrm = {
      scene: new Group(),
      update: vi.fn(),
    } as unknown as VRM;
    const durations = new Map<MotionId, number>([
      ["hand_raising", 0.6],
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
      playReaction: (id, generation, lifecycle) => {
        controller.requestOneShot(id, generation, ({ phase }) => {
          lifecycle(phase);
        });
      },
      requestMotion: (id) => controller.requestPersistentMotion(id),
    };
    const clock = { now: 0, nowMilliseconds: () => clock.now };
    const completed: bigint[] = [];
    const director = new BehaviorDirector(
      new VrmBehaviorApplicator(motionPort),
      (sequence) => completed.push(sequence),
      undefined,
      clock,
    );
    director.setSnapshot(snapshot(1n, { mode: "needsInput" }));
    director.dispatchEvent(event(1n, "requestArrived"));
    clock.now = 160;
    director.tick(0.16, { blinkWeight: 0, vowelWeight: 0 });
    expect(transitionStarts).toEqual(["hand_raising"]);

    director.setSnapshot(snapshot(2n, {
      mode: "error",
    }));
    director.dispatchEvent(event(2n, "turnFailed"));
    controller.update(0.25);
    expect(transitionStarts).toEqual(["hand_raising"]);

    clock.now += 350;
    director.tick(0.35, { blinkWeight: 0, vowelWeight: 0 });
    expect(completed).toEqual([]);
    expect(transitionStarts).toEqual(["hand_raising", "breathing_idle"]);

    clock.now += 160;
    director.tick(0.16, { blinkWeight: 0, vowelWeight: 0 });
    controller.update(0.25);
    expect(controller.snapshot.motion).toBe("thoughtful_head_shake");
    controller.update(0.5);

    expect(completed).toEqual([]);
    clock.now += 800;
    director.tick(0.8, { blinkWeight: 0, vowelWeight: 0 });
    expect(completed).toEqual([2n]);
    expect(director.hasActiveReaction).toBe(false);
    expect(transitionStarts).toEqual([
      "hand_raising",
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
