import { Group, Vector3 } from "three";
import type { VRM } from "@pixiv/three-vrm";
import { describe, expect, it, vi } from "vitest";

import { BehaviorTuning } from "./behaviorTuning";
import {
  VrmBehaviorApplicator,
  type BehaviorMotionPort,
} from "./vrmBehaviorApplicator";

describe("VrmBehaviorApplicator", () => {
  it("applies procedural expressions and the director-selected attention target", () => {
    const requestMotion = vi.fn();
    const port = fakePort({ requestMotion });
    const expressionManager = {
      resetValues: vi.fn(),
      setValue: vi.fn(),
    };
    const lookAt = { autoUpdate: true, lookAt: vi.fn() };
    const vrm = fakeVrm({ expressionManager, lookAt });
    const applicator = new VrmBehaviorApplicator(port);

    applicator.applyPersistent({
      motion: "breathing_idle",
      expression: "sad",
      expressionWeight: 0.35,
      attention: { category: "neutral", target: { x: 0.5, y: 0.5 } },
      placeholder: false,
      speaking: true,
    });
    applicator.applyProcedural({
      attention: { category: "panel", target: { x: 0.75, y: 0.25 } },
      blinkWeight: 0.5,
      expression: null,
      expressionWeight: 0,
      vowelWeight: 0.2,
    });
    applicator.applyTo(vrm, 0.1);

    expect(requestMotion).toHaveBeenCalledWith("breathing_idle");
    expect(expressionManager.resetValues).toHaveBeenCalledOnce();
    expect(expressionManager.setValue).toHaveBeenCalledWith("sad", 0.35);
    expect(expressionManager.setValue).toHaveBeenCalledWith("blink", 0.5);
    expect(expressionManager.setValue).toHaveBeenCalledWith("aa", 0.2);
    expect(lookAt.autoUpdate).toBe(false);
    expect(lookAt.lookAt).toHaveBeenCalledWith(expect.any(Vector3));
    const normalized = normalizedTarget(lookAt.lookAt.mock.calls[0]?.[0] as Vector3);
    const factor = 1 - Math.exp(-1);
    expect(normalized.x).toBeCloseTo(0.5 + 0.25 * factor);
    expect(normalized.y).toBeCloseTo(0.5 - 0.25 * factor);
  });

  it("uses one cadence-independent 100 ms interpolation for every target category", () => {
    const oneStepLookAt = { autoUpdate: true, lookAt: vi.fn() };
    const twoStepLookAt = { autoUpdate: true, lookAt: vi.fn() };
    const oneStep = new VrmBehaviorApplicator(fakePort());
    const twoStep = new VrmBehaviorApplicator(fakePort());
    const behavior = {
      attention: { category: "user" as const, target: { x: 0.9, y: 0.2 } },
      blinkWeight: 0,
      expression: null,
      expressionWeight: 0,
      vowelWeight: 0,
    };
    oneStep.applyProcedural(behavior);
    twoStep.applyProcedural(behavior);

    oneStep.applyTo(fakeVrm({ lookAt: oneStepLookAt }), 0.1);
    const twoStepVrm = fakeVrm({ lookAt: twoStepLookAt });
    twoStep.applyTo(twoStepVrm, 0.05);
    twoStep.applyTo(twoStepVrm, 0.05);

    const oneTarget = normalizedTarget(
      oneStepLookAt.lookAt.mock.calls.at(-1)?.[0] as Vector3,
    );
    const twoTarget = normalizedTarget(
      twoStepLookAt.lookAt.mock.calls.at(-1)?.[0] as Vector3,
    );
    expect(oneTarget.x).toBeCloseTo(twoTarget.x);
    expect(oneTarget.y).toBeCloseTo(twoTarget.y);
    expect(oneTarget.x).toBeCloseTo(0.5 + 0.4 * (1 - Math.exp(-1)));
    expect(BehaviorTuning.attention.gazeTimeConstantMilliseconds).toBe(100);
  });

  it("retargets smoothly from its current interpolated position", () => {
    const lookAt = { autoUpdate: true, lookAt: vi.fn() };
    const vrm = fakeVrm({ lookAt });
    const applicator = new VrmBehaviorApplicator(fakePort());
    applicator.applyProcedural({
      attention: { category: "work", target: { x: 1, y: 0.5 } },
      blinkWeight: 0,
      expression: null,
      expressionWeight: 0,
      vowelWeight: 0,
    });
    applicator.applyTo(vrm, 0.1);
    const before = normalizedTarget(lookAt.lookAt.mock.calls.at(-1)?.[0] as Vector3);

    applicator.applyProcedural({
      attention: { category: "pointer", target: { x: 0, y: 0.5 } },
      blinkWeight: 0,
      expression: null,
      expressionWeight: 0,
      vowelWeight: 0,
    });
    applicator.applyTo(vrm, 0.05);
    const after = normalizedTarget(lookAt.lookAt.mock.calls.at(-1)?.[0] as Vector3);

    const factor = 1 - Math.exp(-0.5);
    expect(after.x).toBeCloseTo(before.x + (0 - before.x) * factor);
    expect(after.x).toBeGreaterThan(0);
    expect(after.y).toBeCloseTo(0.5);
  });

  it("ignores non-finite frame deltas without poisoning the gaze timeline", () => {
    const lookAt = { autoUpdate: true, lookAt: vi.fn() };
    const vrm = fakeVrm({ lookAt });
    const applicator = new VrmBehaviorApplicator(fakePort());
    applicator.applyProcedural({
      attention: { category: "user", target: { x: 0.8, y: 0.2 } },
      blinkWeight: 0,
      expression: null,
      expressionWeight: 0,
      vowelWeight: 0,
    });
    applicator.applyTo(vrm, 0.1);
    const before = normalizedTarget(lookAt.lookAt.mock.calls.at(-1)?.[0] as Vector3);

    applicator.applyTo(vrm, Number.NaN);
    const after = normalizedTarget(lookAt.lookAt.mock.calls.at(-1)?.[0] as Vector3);
    expect(after).toEqual(before);
  });

  it("bridges reactions without installing scene proxies", () => {
    const port = fakePort();
    const applicator = new VrmBehaviorApplicator(port);
    const completion = vi.fn();

    applicator.playReaction(
      { motion: "acknowledging", restrained: false },
      7,
      completion,
    );
    applicator.cancelReaction(8);

    expect(port.playReaction).toHaveBeenCalledWith("acknowledging", 7, completion);
    expect(port.cancelReaction).toHaveBeenCalledWith(8);
  });

  it("applies a transient semantic expression and restores persistent presentation", () => {
    const expressionManager = {
      resetValues: vi.fn(),
      setValue: vi.fn(),
    };
    const applicator = new VrmBehaviorApplicator(fakePort());
    const vrm = fakeVrm({ expressionManager });
    applicator.applyPersistent({
      motion: "breathing_idle",
      expression: "neutral",
      expressionWeight: 1,
      attention: { category: "neutral", target: { x: 0.5, y: 0.5 } },
      placeholder: false,
      speaking: false,
    });

    applicator.applyProcedural({
      attention: { category: "user", target: { x: 0.5, y: 0.35 } },
      blinkWeight: 0,
      vowelWeight: 0,
      expression: "subdued",
      expressionWeight: 1,
    });
    applicator.applyTo(vrm, 0.1);
    expect(expressionManager.setValue).toHaveBeenCalledWith("relaxed", 0.15);

    expressionManager.setValue.mockClear();
    applicator.applyProcedural({
      attention: { category: "neutral", target: { x: 0.5, y: 0.5 } },
      blinkWeight: 0,
      vowelWeight: 0,
      expression: null,
      expressionWeight: 0,
    });
    applicator.applyTo(vrm, 0.1);
    expect(expressionManager.setValue).not.toHaveBeenCalledWith(
      "relaxed",
      expect.anything(),
    );
  });
});

function fakePort(overrides: Partial<BehaviorMotionPort> = {}): BehaviorMotionPort {
  return {
    cancelReaction: vi.fn(),
    playReaction: vi.fn(),
    requestMotion: vi.fn(),
    ...overrides,
  };
}

function fakeVrm(overrides: Record<string, unknown>): VRM {
  return {
    scene: new Group(),
    ...overrides,
  } as unknown as VRM;
}

function normalizedTarget(worldTarget: Vector3): { x: number; y: number } {
  return {
    x: worldTarget.x / 2 + 0.5,
    y: 0.5 - (worldTarget.y - 1.4) / 1.5,
  };
}
