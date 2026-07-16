import { Group, Vector3 } from "three";
import type { VRM } from "@pixiv/three-vrm";
import { describe, expect, it, vi } from "vitest";

import {
  VrmBehaviorApplicator,
  type BehaviorMotionPort,
} from "./vrmBehaviorApplicator";

describe("VrmBehaviorApplicator", () => {
  it("falls talking back to standing idle and applies procedural expressions and gaze", () => {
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
      motion: "talking",
      expression: "sad",
      expressionWeight: 0.35,
      gaze: "panel",
      placeholder: false,
      speaking: true,
      panelSide: "right",
    });
    applicator.applyProcedural({
      blinkWeight: 0.5,
      unattendedGaze: null,
      vowelWeight: 0.2,
      pointer: { x: 0.75, y: 0.25 },
    });
    applicator.applyTo(vrm);

    expect(requestMotion).toHaveBeenCalledWith("standing_idle");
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
      { motion: "arms_dance", restrained: false },
      7,
      completion,
    );
    applicator.cancelReaction(8);

    expect(port.playReaction).toHaveBeenCalledWith("arms_dance", 7, completion);
    expect(port.cancelReaction).toHaveBeenCalledWith(8);
  });
});
