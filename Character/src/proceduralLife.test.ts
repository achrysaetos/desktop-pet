import type { VRM } from "@pixiv/three-vrm";
import { describe, expect, it, vi } from "vitest";

import {
  BlinkController,
  GazeController,
  OWNED_EXPRESSION_CHANNELS,
  ProceduralLife,
  applyProceduralFrame,
} from "./proceduralLife";

function sequenceRandom(values: readonly number[]): () => number {
  let index = 0;
  return () => values[index++] ?? values.at(-1) ?? 0;
}

describe("procedural life", () => {
  it("schedules deterministic blinks between 2.5 and 6 seconds", () => {
    const early = new BlinkController(sequenceRandom([0, 0.5, 0]));
    expect(early.update(2.49)).toBe(0);
    expect(early.update(0.05)).toBeGreaterThan(0);

    const late = new BlinkController(sequenceRandom([1, 0.5, 0]));
    expect(late.update(5.99)).toBe(0);
    expect(late.update(0.05)).toBeGreaterThan(0);
  });

  it("uses a ten-percent random branch for a double blink", () => {
    const blink = new BlinkController(sequenceRandom([0, 0.09, 0]));
    blink.update(2.54);
    expect(blink.update(0.2)).toBe(0);
    expect(blink.update(0.04)).toBeGreaterThan(0);
  });

  it("damps gaze within normal and Reduce Motion limits", () => {
    const gaze = new GazeController();
    gaze.setTarget(1, 1, true);

    const normal = gaze.update(10, false);
    expect(normal.yaw).toBeCloseTo((18 * Math.PI) / 180, 5);
    expect(normal.pitch).toBeCloseTo((-12 * Math.PI) / 180, 5);

    const reduced = gaze.update(10, true);
    expect(reduced.yaw).toBeCloseTo((6 * Math.PI) / 180, 5);
    expect(reduced.pitch).toBeCloseTo((-4 * Math.PI) / 180, 5);
  });

  it("publishes every exclusively owned face channel each frame", () => {
    const life = new ProceduralLife(sequenceRandom([1, 1, 1]));
    life.configure(true);
    life.setIntent("pleased", true, "speechBubble");
    const frame = life.update(0.2);

    expect(Object.keys(frame.expressions).sort()).toEqual(
      [...OWNED_EXPRESSION_CHANNELS].sort(),
    );
    expect(frame.expressions.happy).toBeGreaterThan(0);
    expect(
      frame.expressions.aa +
        frame.expressions.ih +
        frame.expressions.ou +
        frame.expressions.ee +
        frame.expressions.oh,
    ).toBeGreaterThan(0);
    expect(Math.abs(frame.gaze.yaw)).toBeLessThanOrEqual(
      (6 * Math.PI) / 180,
    );
  });

  it("applies only owned expressions and bounded look-at angles", () => {
    const life = new ProceduralLife(sequenceRandom([1, 1, 1]));
    life.configure(true);
    life.setIntent("neutral", false, "cursor");
    life.setAttentionTarget(1, -1, true);
    const frame = life.update(10);
    const setValue = vi.fn();
    const lookAt = { autoUpdate: true, yaw: 0, pitch: 0 };
    const vrm = {
      expressionManager: { setValue },
      lookAt,
    } as unknown as VRM;

    applyProceduralFrame(vrm, frame);

    expect(setValue.mock.calls.map(([channel]) => channel)).toEqual(
      OWNED_EXPRESSION_CHANNELS,
    );
    expect(lookAt.autoUpdate).toBe(false);
    expect(lookAt.yaw).toBeCloseTo(6, 5);
    expect(lookAt.pitch).toBeCloseTo(4, 5);
  });

  it("uses semantic attention to gate procedural gaze", () => {
    const life = new ProceduralLife(sequenceRandom([1, 1, 1]));
    life.setAttentionTarget(1, 0, true);
    life.setIntent("neutral", false, "none");

    expect(life.update(10).gaze.yaw).toBe(0);

    life.setIntent("neutral", false, "cursor");
    expect(life.update(10).gaze.yaw).toBeCloseTo(
      (18 * Math.PI) / 180,
      5,
    );
  });
});
