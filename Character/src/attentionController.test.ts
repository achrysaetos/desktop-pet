import { describe, expect, it } from "vitest";

import { AttentionController } from "./attentionController";

describe("AttentionController", () => {
  it("makes entry into the inclusive personal region salient for one dwell", () => {
    const attention = new AttentionController();

    expect(resolve(attention, 0)).toMatchObject({
      target: "neutral",
      blinkRequested: false,
    });
    attention.observePointer({ x: 0.1, y: 0.5 }, 50);
    expect(resolve(attention, 50).target).toBe("neutral");

    attention.observePointer({ x: 0.2, y: 0.7 }, 100);
    expect(resolve(attention, 100, { stableDuringPerform: true })).toEqual({
      target: "pointer",
      point: { x: 0.2, y: 0.7 },
      stableDuringPerform: true,
      blinkRequested: true,
    });
    expect(resolve(attention, 100).blinkRequested).toBe(false);
  });

  it("accepts direct interaction outside the personal region", () => {
    const attention = new AttentionController();
    resolve(attention, 0);

    attention.observePointer({ x: 0.05, y: 0.9 }, 100, true);

    expect(resolve(attention, 100)).toMatchObject({
      target: "pointer",
      point: { x: 0.05, y: 0.9 },
    });
  });

  it("uses normalized units per second for sharp motion after quiet", () => {
    const attention = new AttentionController();
    attention.observePointer({ x: 0.05, y: 0.9 }, 0);
    resolve(attention, 0);

    attention.observePointer({ x: 0.86, y: 0.9 }, 900);

    expect(resolve(attention, 900)).toMatchObject({
      target: "pointer",
      point: { x: 0.86, y: 0.9 },
    });
  });

  it("does not acquire for sharp motion just below the speed threshold", () => {
    const attention = new AttentionController();
    attention.observePointer({ x: 0.05, y: 0.9 }, 0);
    resolve(attention, 0);

    attention.observePointer({ x: 0.859_999_1, y: 0.9 }, 900);

    expect(resolve(attention, 900).target).toBe("neutral");
  });

  it("does not acquire for fast displacement before the quiet interval", () => {
    const attention = new AttentionController();
    attention.observePointer({ x: 0.05, y: 0.9 }, 0);
    resolve(attention, 0);

    attention.observePointer({ x: 0.95, y: 0.9 }, 899);

    expect(resolve(attention, 899).target).toBe("neutral");
  });

  it("updates the point without blinking while its target class is unchanged", () => {
    const attention = new AttentionController();
    resolve(attention, 0);
    attention.observePointer({ x: 0.4, y: 0.4 }, 100, true);
    expect(resolve(attention, 100).blinkRequested).toBe(true);

    attention.observePointer({ x: 0.6, y: 0.5 }, 200);

    expect(resolve(attention, 200)).toEqual({
      target: "pointer",
      point: { x: 0.6, y: 0.5 },
      stableDuringPerform: false,
      blinkRequested: false,
    });
  });

  it("does not let small continuous motion renew the 900ms dwell", () => {
    const attention = new AttentionController();
    resolve(attention, 0);
    attention.observePointer({ x: 0.05, y: 0.9 }, 0, true);

    for (let now = 100; now <= 800; now += 100) {
      attention.observePointer({ x: 0.05 + now / 10_000, y: 0.9 }, now);
    }

    expect(resolve(attention, 899).target).toBe("pointer");
    expect(resolve(attention, 900).target).toBe("neutral");
  });

  it("lets semantic panel and user targets immediately outrank pointer", () => {
    const attention = new AttentionController();
    resolve(attention, 0);
    attention.observePointer({ x: 0.5, y: 0.5 }, 100, true);
    expect(resolve(attention, 100).target).toBe("pointer");

    expect(resolve(attention, 200, {
      semanticTarget: "panel",
      panelSide: "left",
    })).toEqual({
      target: "panel",
      point: { x: 0.25, y: 0.45 },
      stableDuringPerform: false,
      blinkRequested: true,
    });
    expect(resolve(attention, 300, { semanticTarget: "user" })).toMatchObject({
      target: "user",
      blinkRequested: true,
    });
  });

  it("lets semantic ambient attention immediately outrank pointer dwell", () => {
    const attention = new AttentionController();
    resolve(attention, 0);
    attention.observePointer({ x: 0.5, y: 0.5 }, 100, true);
    expect(resolve(attention, 100).target).toBe("pointer");

    expect(resolve(attention, 200, {
      semanticTarget: "ambient",
      stableDuringPerform: true,
    })).toEqual({
      target: "ambient",
      point: null,
      stableDuringPerform: true,
      blinkRequested: true,
    });
    expect(resolve(attention, 300, {
      semanticTarget: "ambient",
      stableDuringPerform: false,
    })).toEqual({
      target: "ambient",
      point: null,
      stableDuringPerform: false,
      blinkRequested: false,
    });
  });

  it("uses dwell and four-second habituation to prevent pointer thrash", () => {
    const attention = new AttentionController();
    resolve(attention, 0);
    attention.observePointer({ x: 0.05, y: 0.9 }, 0, true);

    expect(resolve(attention, 899).target).toBe("pointer");
    expect(resolve(attention, 900).target).toBe("neutral");
    attention.observePointer({ x: 0.06, y: 0.9 }, 901, true);
    expect(resolve(attention, 901).target).toBe("neutral");
    attention.observePointer({ x: 0.07, y: 0.9 }, 4_899, true);
    expect(resolve(attention, 4_899).target).toBe("neutral");

    attention.observePointer({ x: 0.08, y: 0.9 }, 4_900, true);
    expect(resolve(attention, 4_900).target).toBe("pointer");
  });

  it("never selects pointer under reduced motion but preserves semantic attention", () => {
    const attention = new AttentionController();
    resolve(attention, 0);
    attention.observePointer({ x: 0.5, y: 0.5 }, 100, true);

    expect(resolve(attention, 100, { reducedMotion: true })).toMatchObject({
      target: "neutral",
      point: null,
    });
    expect(resolve(attention, 200, {
      reducedMotion: true,
      semanticTarget: "work",
      stableDuringPerform: true,
    })).toMatchObject({
      target: "work",
      stableDuringPerform: true,
    });
    expect(resolve(attention, 300).target).toBe("neutral");
  });

  it("ignores invalid and nonmonotonic times and reset clears attention state", () => {
    const attention = new AttentionController();
    attention.reset(1_000);
    attention.observePointer({ x: 0.05, y: 0.9 }, 1_000);
    attention.observePointer({ x: 0.95, y: 0.9 }, Number.NaN, true);
    attention.observePointer({ x: 0.95, y: 0.9 }, 999, true);
    expect(resolve(attention, 1_000).target).toBe("neutral");

    attention.observePointer({ x: 0.95, y: 0.9 }, 2_000);
    expect(resolve(attention, 2_000).target).toBe("pointer");
    expect(resolve(attention, 1_500).target).toBe("pointer");
    expect(resolve(attention, Number.POSITIVE_INFINITY).target).toBe("pointer");

    attention.reset(3_000);
    expect(resolve(attention, 3_000)).toEqual({
      target: "neutral",
      point: null,
      stableDuringPerform: false,
      blinkRequested: false,
    });
  });
});

function resolve(
  attention: AttentionController,
  nowMilliseconds: number,
  overrides: Partial<Parameters<AttentionController["resolve"]>[0]> = {},
) {
  return attention.resolve({
    nowMilliseconds,
    semanticTarget: "neutral",
    panelSide: null,
    reducedMotion: false,
    stableDuringPerform: false,
    ...overrides,
  });
}
