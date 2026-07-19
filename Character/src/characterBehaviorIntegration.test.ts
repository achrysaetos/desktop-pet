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
import { type MotionId } from "./catalog";
import type { CharacterEvent, CharacterSnapshot } from "./protocol";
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
  it("transfers a fading one-shot to the latest reaction generation", async () => {
    const vrm = {
      scene: new Group(),
      update: vi.fn(),
    } as unknown as VRM;
    const durations = new Map<MotionId, number>([
      ["nod", 0.6],
      ["head_shake", 0.5],
    ]);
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
      cancelReaction: vi.fn(),
      playReaction: (id, _generation, completion) => {
        controller.requestMotion(id, completion);
      },
      requestMotion: (id) => controller.requestMotion(id),
    };
    const completed: bigint[] = [];
    const director = new BehaviorDirector(
      new VrmBehaviorApplicator(motionPort),
      (sequence) => completed.push(sequence),
    );
    director.setSnapshot(snapshot(1n));
    director.dispatchEvent(event(1n, "requestArrived"));
    await vi.waitFor(() => expect(transitionStarts).toEqual(["nod"]));
    controller.update(0.1);

    director.setSnapshot(snapshot(2n, {
      isStreaming: true,
      mode: "working",
    }));
    director.dispatchEvent(event(2n, "requestArrived"));
    director.dispatchEvent(event(3n, "turnFailed"));
    expect(transitionStarts).toEqual(["nod"]);

    controller.update(0.15);
    controller.update(0.36);

    await vi.waitFor(() =>
      expect(transitionStarts).toEqual(["nod", "standing_idle"]),
    );

    expect(completed).toEqual([2n]);
    expect(controller.snapshot.motion).toBe("standing_idle");
    expect(director.hasActiveReaction).toBe(true);
    expect(transitionStarts).toEqual(["nod", "standing_idle"]);

    controller.update(0.25);
    await vi.waitFor(() =>
      expect(controller.snapshot.motion).toBe("head_shake"),
    );
    expect(controller.snapshot.motion).toBe("head_shake");
    controller.update(0.25);
    controller.update(0.3);

    await vi.waitFor(() => expect(completed).toEqual([2n, 3n]));

    expect(completed).toEqual([2n, 3n]);
    expect(director.hasActiveReaction).toBe(false);
    expect(transitionStarts).toEqual([
      "nod",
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
    importance: kind === "turnFailed" ? "critical" : "normal",
    kind,
  };
}
