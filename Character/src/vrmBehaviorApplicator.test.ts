import { Group, Vector3 } from "three";
import type { VRM } from "@pixiv/three-vrm";
import { describe, expect, it, vi } from "vitest";

import type { BehaviorPresentation } from "./behaviorDirector";
import {
  VrmBehaviorApplicator,
  type BehaviorMotionPort,
} from "./vrmBehaviorApplicator";

describe("VrmBehaviorApplicator", () => {
  it("forwards the director-selected idle without making a semantic motion choice", () => {
    const port = motionPort();
    const applicator = new VrmBehaviorApplicator(port);

    applicator.applyPresentation(presentation({ motion: "v2_happy_idle" }));

    expect(port.requestMotion).toHaveBeenCalledWith("v2_happy_idle");
  });

  it("maps started playback to the controller completion callback", async () => {
    let onFinished: (() => void) | undefined;
    const port = motionPort({
      requestMotion: vi.fn(async (_id, completion) => {
        onFinished = completion;
        return "started" as const;
      }),
    });
    const applicator = new VrmBehaviorApplicator(port);
    const completion = vi.fn();

    applicator.playFullBody({ motion: "nod", generation: 7 }, completion);
    await vi.waitFor(() => expect(port.requestMotion).toHaveBeenCalledOnce());
    expect(completion).not.toHaveBeenCalled();
    onFinished?.();

    expect(completion).toHaveBeenCalledWith("finished");
  });

  it("maps unavailable and ignores superseded playback generations", async () => {
    const unavailable = motionPort({
      requestMotion: vi.fn(async () => "unavailable" as const),
    });
    const unavailableCompletion = vi.fn();
    new VrmBehaviorApplicator(unavailable).playFullBody(
      { motion: "nod", generation: 2 },
      unavailableCompletion,
    );
    await vi.waitFor(() => expect(unavailableCompletion).toHaveBeenCalledWith("unavailable"));

    const superseded = motionPort({
      requestMotion: vi.fn(async () => "superseded" as const),
    });
    const supersededCompletion = vi.fn();
    new VrmBehaviorApplicator(superseded).playFullBody(
      { motion: "nod", generation: 3 },
      supersededCompletion,
    );
    await Promise.resolve();
    await Promise.resolve();
    expect(supersededCompletion).not.toHaveBeenCalled();
  });

  it("defensively maps a rejected full-body request to unavailable", async () => {
    const port = motionPort({
      requestMotion: vi.fn(async () => {
        throw new Error("unexpected playback rejection");
      }),
    });
    const completion = vi.fn();
    const applicator = new VrmBehaviorApplicator(port);

    applicator.playFullBody({ motion: "nod", generation: 6 }, completion);

    await vi.waitFor(() => {
      expect(completion).toHaveBeenCalledOnce();
    });
    expect(completion).toHaveBeenCalledWith("unavailable");
  });

  it("invalidates obsolete async completions when full-body playback is canceled", async () => {
    let onFinished: (() => void) | undefined;
    const port = motionPort({
      requestMotion: vi.fn(async (_id, completion) => {
        onFinished = completion;
        return "started" as const;
      }),
    });
    const applicator = new VrmBehaviorApplicator(port);
    const completion = vi.fn();
    applicator.playFullBody({ motion: "nod", generation: 4 }, completion);
    await Promise.resolve();

    applicator.cancelFullBody(5);
    onFinished?.();

    expect(port.cancelFullBody).toHaveBeenCalledWith(5);
    expect(completion).not.toHaveBeenCalled();
  });

  it("applies director-resolved attention, expression, blink, and speech physiology", () => {
    const port = motionPort();
    const expressionManager = { resetValues: vi.fn(), setValue: vi.fn() };
    const lookAt = { autoUpdate: true, lookAt: vi.fn(), reset: vi.fn() };
    const vrm = {
      scene: new Group(),
      expressionManager,
      lookAt,
    } as unknown as VRM;
    const applicator = new VrmBehaviorApplicator(port);
    const state = presentation({
      expression: "happy",
      expressionWeight: 0.65,
      speaking: true,
      attention: {
        target: "panel",
        point: { x: 0.75, y: 0.45 },
        stableDuringPerform: true,
        blinkRequested: true,
      },
    });

    applicator.applyPresentation(state);
    applicator.applyPhysiology(
      { blinkWeight: 0.5, vowelWeight: 0.2 },
      { ...state.attention, blinkRequested: false },
    );
    applicator.applyTo(vrm);

    expect(expressionManager.resetValues).toHaveBeenCalledOnce();
    expect(expressionManager.setValue).toHaveBeenCalledWith("happy", 0.65);
    expect(expressionManager.setValue).toHaveBeenCalledWith("blink", 1);
    expect(expressionManager.setValue).toHaveBeenCalledWith("aa", 0.2);
    expect(lookAt.autoUpdate).toBe(false);
    expect(lookAt.lookAt).toHaveBeenCalledWith(expect.any(Vector3));
    const target = lookAt.lookAt.mock.calls[0]?.[0] as Vector3;
    expect(target.x).toBeCloseTo(0.5);
    expect(target.y).toBeCloseTo(1.475);

    expressionManager.setValue.mockClear();
    applicator.applyTo(vrm);
    expect(expressionManager.setValue).toHaveBeenCalledWith("blink", 0.5);
  });

  it("holds the captured presentation gaze while perform attention is stable", () => {
    const applicator = new VrmBehaviorApplicator(motionPort());
    const lookAt = { autoUpdate: true, lookAt: vi.fn(), reset: vi.fn() };
    const vrm = {
      scene: new Group(),
      lookAt,
    } as unknown as VRM;
    applicator.applyPresentation(presentation({
      attention: {
        target: "pointer",
        point: { x: 0.25, y: 0.25 },
        stableDuringPerform: true,
        blinkRequested: false,
      },
    }));
    applicator.applyPhysiology(
      { blinkWeight: 0, vowelWeight: 0 },
      {
        target: "pointer",
        point: { x: 0.75, y: 0.75 },
        stableDuringPerform: true,
        blinkRequested: false,
      },
    );

    applicator.applyTo(vrm);

    const stableTarget = lookAt.lookAt.mock.calls[0]?.[0] as Vector3;
    expect(stableTarget.x).toBeCloseTo(-0.5);
    expect(stableTarget.y).toBeCloseTo(1.775);
  });
});

function motionPort(overrides: Partial<BehaviorMotionPort> = {}): BehaviorMotionPort & {
  requestMotion: ReturnType<typeof vi.fn>;
  cancelFullBody: ReturnType<typeof vi.fn>;
} {
  return {
    cancelFullBody: vi.fn(),
    requestMotion: vi.fn(async () => "started" as const),
    ...overrides,
  } as BehaviorMotionPort & {
    requestMotion: ReturnType<typeof vi.fn>;
    cancelFullBody: ReturnType<typeof vi.fn>;
  };
}

function presentation(
  overrides: Partial<BehaviorPresentation> = {},
): BehaviorPresentation {
  return {
    motion: "standing_idle",
    expression: "neutral",
    expressionWeight: 1,
    attention: {
      target: "ambient",
      point: null,
      stableDuringPerform: false,
      blinkRequested: false,
    },
    speaking: false,
    ...overrides,
  };
}
