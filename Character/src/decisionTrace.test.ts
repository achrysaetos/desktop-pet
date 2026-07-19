import { describe, expect, it } from "vitest";

import { MOTIONS } from "./motionManifest";
import {
  BEHAVIOR_CAUSE_KINDS,
  BEHAVIOR_IDS,
} from "./behaviorDefinitions";
import {
  DECISION_REJECTION_REASONS,
  DecisionTrace,
  type DecisionTraceEntry,
} from "./decisionTrace";

const MODES = [
  "offline",
  "connecting",
  "needsFolder",
  "ready",
  "working",
  "needsApproval",
  "needsInput",
  "needsAttention",
  "unknown",
  "error",
] as const;
const OUTCOMES = ["selected", "completed", "interrupted", "unavailable"] as const;
const ALLOWED_STRINGS = new Set<string>([
  ...BEHAVIOR_CAUSE_KINDS,
  ...BEHAVIOR_IDS,
  ...DECISION_REJECTION_REASONS,
  ...MODES,
  ...OUTCOMES,
  ...MOTIONS.map(({ id }) => id),
]);

function entry(at: number): DecisionTraceEntry {
  return {
    at,
    cause: "drive",
    mode: "ready",
    stateBefore: { energy: 0.5, restlessness: 0.25, engagement: 0.4, valence: 0 },
    eligible: [{ id: "quietPresence", score: at / 10 }],
    rejected: [{ id: "survey", reason: "cooldown" }],
    selected: "quietPresence",
    motion: "standing_idle",
    motionDebt: 0.1,
    outcome: "selected",
  };
}

function assertSafeFrozenValue(value: unknown): void {
  if (value === null || typeof value === "boolean") {
    return;
  }
  if (typeof value === "number") {
    expect(Number.isFinite(value)).toBe(true);
    return;
  }
  if (typeof value === "string") {
    expect(ALLOWED_STRINGS.has(value)).toBe(true);
    return;
  }
  expect(typeof value).toBe("object");
  expect(Object.isFrozen(value)).toBe(true);
  if (Array.isArray(value)) {
    value.forEach(assertSafeFrozenValue);
    return;
  }
  expect(Object.getPrototypeOf(value)).toBe(Object.prototype);
  Object.values(value as Record<string, unknown>).forEach(assertSafeFrozenValue);
}

describe("DecisionTrace", () => {
  it("retains only the last entries as deeply immutable safe snapshots", () => {
    const trace = new DecisionTrace(3);
    trace.push(entry(1));
    const second = entry(2);
    trace.push(second);
    second.stateBefore.energy = 0.99;
    (second.eligible[0] as { score: number }).score = 99;
    trace.push(entry(3));
    const fourth = { ...entry(4), internalTask: "never retain this" } as DecisionTraceEntry;
    trace.push(fourth);

    const snapshots = trace.entries();
    expect(snapshots.map(({ at }) => at)).toEqual([2, 3, 4]);
    expect(snapshots[0]!.stateBefore.energy).toBe(0.5);
    expect(snapshots[0]!.eligible[0]!.score).toBe(0.2);
    expect(snapshots[2]).not.toHaveProperty("internalTask");
    assertSafeFrozenValue(snapshots);
    expect(trace.entries()).not.toBe(snapshots);
    expect(trace.entries()[0]).not.toBe(snapshots[0]);
    expect(() => {
      (snapshots[0]!.stateBefore as { energy: number }).energy = 1;
    }).toThrow();
  });

  it.each([0, 257, 1.5, Number.NaN])("rejects invalid capacity %s", (capacity) => {
    expect(() => new DecisionTrace(capacity)).toThrow(/capacity/i);
  });

  it("defaults to a capacity of 64", () => {
    const trace = new DecisionTrace();
    for (let index = 0; index < 65; index += 1) {
      trace.push(entry(index));
    }
    expect(trace.entries()).toHaveLength(64);
    expect(trace.entries()[0]!.at).toBe(1);
  });

  it("rejects nonfinite numbers and unrecognized rejection strings", () => {
    const trace = new DecisionTrace();
    expect(() => trace.push({ ...entry(1), at: Number.POSITIVE_INFINITY })).toThrow(/finite/i);
    expect(() => trace.push({
      ...entry(1),
      rejected: [{ id: "survey", reason: "private task text" as "cooldown" }],
    })).toThrow(/rejection/i);
    expect(() => trace.push({
      ...entry(1),
      eligible: [{ id: "quietPresence", score: Number.NaN }],
    })).toThrow(/finite/i);
    expect(() => trace.push({
      ...entry(1),
      stateBefore: { ...entry(1).stateBefore, valence: Number.NEGATIVE_INFINITY },
    })).toThrow(/finite/i);
    expect(() => trace.push({ ...entry(1), motionDebt: Number.NaN })).toThrow(/finite/i);
  });
});
