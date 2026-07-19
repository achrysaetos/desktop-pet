import { describe, expect, it } from "vitest";

import type { CharacterSnapshot } from "./protocol";
import {
  advanceLifeState,
  applyLifeEffect,
  applyOutcomeImpulse,
  initialLifeState,
  type LifeState,
} from "./lifeState";

const readySnapshot: CharacterSnapshot = {
  protocolVersion: 3,
  revision: 1n,
  mode: "ready",
  isStreaming: false,
  hasActiveTool: false,
  reducedMotion: false,
  renderPolicy: "active",
  avatar: "female",
  scale: "medium",
  panelSide: null,
  dancing: false,
  temperament: {
    vitality: 0.6,
    curiosity: 0.5,
    sociability: 0.4,
    expressiveness: 0.3,
    seed: 1n,
  },
};

const state: LifeState = {
  energy: 0.2,
  restlessness: 0.2,
  engagement: 0.2,
  valence: 0.6,
};

describe("life state", () => {
  it("initializes exactly four bounded values from the snapshot temperament", () => {
    const initial = initialLifeState(readySnapshot);

    expect(initial).toMatchObject({
      restlessness: 0.15,
      engagement: 0.35,
      valence: 0,
    });
    expect(initial.energy).toBeCloseTo(0.65);
    expect(Object.keys(initial)).toEqual([
      "energy",
      "restlessness",
      "engagement",
      "valence",
    ]);
  });

  it.each([
    ["working", { mode: "working" as const }, 0.85],
    ["streaming", { isStreaming: true }, 0.85],
    ["attention", { mode: "needsAttention" as const }, 0.95],
    ["input", { mode: "needsInput" as const }, 0.95],
    ["approval", { mode: "needsApproval" as const }, 0.95],
    ["offline", { mode: "offline" as const }, 0.15],
  ])("initializes %s engagement at its mode target", (_label, overrides, engagement) => {
    expect(initialLifeState({ ...readySnapshot, ...overrides }).engagement).toBe(engagement);
  });

  it.each([
    ["zero", 0, 0],
    ["negative", -1, 0],
    ["NaN", Number.NaN, 0],
    ["infinity", Number.POSITIVE_INFINITY, 0],
    ["huge", 1_000_000, 60],
  ])("clamps %s elapsed time safely", (_label, elapsedSeconds, expectedSeconds) => {
    const result = advanceLifeState(state, {
      elapsedSeconds,
      snapshot: readySnapshot,
      quiet: true,
    });
    const expected = advanceLifeState(state, {
      elapsedSeconds: expectedSeconds,
      snapshot: readySnapshot,
      quiet: true,
    });

    expect(result).toEqual(expected);
    expect(Object.values(result).every(Number.isFinite)).toBe(true);
    expect(result.energy).toBeGreaterThanOrEqual(0);
    expect(result.energy).toBeLessThanOrEqual(1);
    expect(result.restlessness).toBeGreaterThanOrEqual(0);
    expect(result.restlessness).toBeLessThanOrEqual(1);
    expect(result.engagement).toBeGreaterThanOrEqual(0);
    expect(result.engagement).toBeLessThanOrEqual(1);
    expect(result.valence).toBeGreaterThanOrEqual(-1);
    expect(result.valence).toBeLessThanOrEqual(1);
  });

  it("restores energy and raises restlessness during quiet ready time", () => {
    const result = advanceLifeState(
      { energy: 0, restlessness: 0, engagement: 0.35, valence: 0 },
      { elapsedSeconds: 60, snapshot: readySnapshot, quiet: true },
    );

    expect(result.energy).toBeGreaterThan(0);
    expect(result.restlessness).toBeGreaterThan(0);
  });

  it("raises engagement while working", () => {
    const result = advanceLifeState(state, {
      elapsedSeconds: 60,
      snapshot: { ...readySnapshot, mode: "working" },
      quiet: false,
    });

    expect(result.engagement).toBeGreaterThan(state.engagement);
    expect(result.engagement).toBeLessThanOrEqual(0.85);
  });

  it.each([
    ["working", { mode: "working" as const }],
    ["streaming", { isStreaming: true }],
  ])("recovers energy without raising restlessness during quiet %s time", (_label, overrides) => {
    const result = advanceLifeState(state, {
      elapsedSeconds: 60,
      snapshot: { ...readySnapshot, ...overrides },
      quiet: true,
    });

    expect(result.energy).toBeGreaterThan(state.energy);
    expect(result.restlessness).toBe(state.restlessness);
  });

  it("does not recover energy or raise restlessness during suspended time", () => {
    const suspended = advanceLifeState(state, {
      elapsedSeconds: 60,
      snapshot: { ...readySnapshot, renderPolicy: "suspended" },
      quiet: true,
    });

    expect(suspended.energy).toBe(state.energy);
    expect(suspended.restlessness).toBe(state.restlessness);
  });

  it("applies valid positive and negative valence effects", () => {
    expect(applyLifeEffect(state, { valence: 0.25 }).valence).toBeGreaterThan(state.valence);
    expect(applyLifeEffect(state, { valence: -0.9 }).valence).toBeLessThan(state.valence);
  });

  it("applies bounded semantic outcome impulses with explicit signs", () => {
    const neutral = { ...state, valence: 0 };

    expect(applyOutcomeImpulse(neutral, "success").valence).toBeGreaterThan(0);
    expect(applyOutcomeImpulse(neutral, "failure").valence).toBeLessThan(0);
    expect(applyOutcomeImpulse(neutral, "interruption").valence).toBeLessThan(0);
    expect(applyOutcomeImpulse({ ...state, valence: 0.95 }, "success").valence).toBe(1);
    expect(applyOutcomeImpulse({ ...state, valence: -0.95 }, "failure").valence).toBe(-1);
  });

  it("moves recovery valence toward neutral without overshooting", () => {
    expect(
      applyLifeEffect({ ...state, valence: -0.1 }, { valenceRecovery: 0.15 }).valence,
    ).toBe(0);
    expect(
      applyLifeEffect({ ...state, valence: -0.8 }, { valenceRecovery: 0.15 }).valence,
    ).toBeCloseTo(-0.65);
    expect(
      applyLifeEffect({ ...state, valence: 0.1 }, { valenceRecovery: 0.15 }).valence,
    ).toBe(0);
  });

  it("treats invalid effects as zero", () => {
    expect(
      applyLifeEffect(state, {
        energy: Number.NaN,
        restlessness: Number.POSITIVE_INFINITY,
        engagement: Number.NEGATIVE_INFINITY,
        valence: Number.NaN,
      }),
    ).toEqual(state);
  });

  it("decays valence toward zero without crossing it", () => {
    const positive = advanceLifeState(state, {
      elapsedSeconds: 60,
      snapshot: readySnapshot,
      quiet: false,
    }).valence;
    const negative = advanceLifeState({ ...state, valence: -0.6 }, {
      elapsedSeconds: 60,
      snapshot: readySnapshot,
      quiet: false,
    }).valence;

    expect(positive).toBeGreaterThan(0);
    expect(positive).toBeLessThan(state.valence);
    expect(negative).toBeLessThan(0);
    expect(negative).toBeGreaterThan(-0.6);
  });

  it("produces the same result across equivalent frame partitions", () => {
    const whole = advanceLifeState(state, {
      elapsedSeconds: 60,
      snapshot: readySnapshot,
      quiet: true,
    });
    let partitioned = state;
    for (let frame = 0; frame < 6; frame += 1) {
      partitioned = advanceLifeState(partitioned, {
        elapsedSeconds: 10,
        snapshot: readySnapshot,
        quiet: true,
      });
    }

    for (const value of Object.keys(whole) as (keyof LifeState)[]) {
      expect(partitioned[value]).toBeCloseTo(whole[value], 12);
    }
  });
});
