import { Group, Vector3 } from "three";
import type { VRM } from "@pixiv/three-vrm";
import { describe, expect, it, vi } from "vitest";

import {
  VrmBehaviorApplicator,
  type BehaviorMotionPort,
} from "./vrmBehaviorApplicator";

describe("VrmBehaviorApplicator", () => {
  it("keeps streaming on breathing idle and applies procedural expressions and gaze", () => {
    const requestMotion = vi.fn();
    const port: BehaviorMotionPort = {
      cancelReaction: vi.fn(),
      playReaction: vi.fn(),
      requestMotion,
    };
    const expressionManager = {
      resetValues: vi.fn(),
      setValue: vi.fn(),
    };
    const lookAt = { autoUpdate: true, lookAt: vi.fn() };
    const vrm = {
      scene: new Group(),
      expressionManager,
      lookAt,
    } as unknown as VRM;
    const applicator = new VrmBehaviorApplicator(port);

    applicator.applyPersistent({
      motion: "breathing_idle",
      expression: "sad",
      expressionWeight: 0.35,
      gaze: "panel",
      placeholder: false,
      speaking: true,
      panelTarget: { x: 0.75, y: 0.25 },
    });
    applicator.applyProcedural({
      blinkWeight: 0.5,
      unattendedGaze: null,
      vowelWeight: 0.2,
      pointer: { x: 0.75, y: 0.25 },
    });
    applicator.applyTo(vrm);

    expect(requestMotion).toHaveBeenCalledWith("breathing_idle");
    expect(expressionManager.resetValues).toHaveBeenCalledOnce();
    expect(expressionManager.setValue).toHaveBeenCalledWith("sad", 0.35);
    expect(expressionManager.setValue).toHaveBeenCalledWith("blink", 0.5);
    expect(expressionManager.setValue).toHaveBeenCalledWith("aa", 0.2);
    expect(lookAt.autoUpdate).toBe(false);
    expect(lookAt.lookAt).toHaveBeenCalledWith(expect.any(Vector3));
  });

  it("bridges reactions without installing scene proxies", () => {
    const port: BehaviorMotionPort = {
      cancelReaction: vi.fn(),
      playReaction: vi.fn(),
      requestMotion: vi.fn(),
    };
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

  it("lets semantic panel gaze override pointer and unattended ambient gaze", () => {
    const port: BehaviorMotionPort = {
      cancelReaction: vi.fn(),
      playReaction: vi.fn(),
      requestMotion: vi.fn(),
    };
    const lookAt = { autoUpdate: true, lookAt: vi.fn() };
    const vrm = {
      scene: new Group(),
      lookAt,
    } as unknown as VRM;
    const applicator = new VrmBehaviorApplicator(port);

    applicator.applyPersistent({
      motion: "breathing_idle",
      expression: "surprised",
      expressionWeight: 1,
      gaze: "panel",
      placeholder: false,
      speaking: false,
      panelTarget: { x: 0.75, y: 0.45 },
    });
    applicator.applyProcedural({
      blinkWeight: 0,
      unattendedGaze: { x: 0, y: 0 },
      vowelWeight: 0,
      pointer: { x: 0, y: 1 },
    });
    applicator.applyTo(vrm);

    const target = lookAt.lookAt.mock.calls[0]?.[0] as Vector3;
    expect(target.x).toBeCloseTo(0.5);
    expect(target.y).toBeCloseTo(1.475);
  });

  it("uses deterministic searching gaze while connecting", () => {
    const port: BehaviorMotionPort = {
      cancelReaction: vi.fn(),
      playReaction: vi.fn(),
      requestMotion: vi.fn(),
    };
    const lookAt = { autoUpdate: true, lookAt: vi.fn() };
    const vrm = {
      scene: new Group(),
      lookAt,
    } as unknown as VRM;
    const applicator = new VrmBehaviorApplicator(port);

    applicator.applyPersistent({
      motion: "breathing_idle",
      expression: "searching",
      expressionWeight: 1,
      gaze: "searching",
      placeholder: false,
      speaking: false,
      panelTarget: null,
    });
    applicator.applyProcedural({
      blinkWeight: 0,
      unattendedGaze: { x: 0, y: 1 },
      vowelWeight: 0,
      pointer: { x: 0, y: 1 },
    });
    applicator.applyTo(vrm);

    const target = lookAt.lookAt.mock.calls[0]?.[0] as Vector3;
    expect(target.x).toBeCloseTo(0.3);
    expect(target.y).toBeCloseTo(1.52);
  });
});
