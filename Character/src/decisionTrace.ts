import {
  BEHAVIOR_CAUSE_KINDS,
  BEHAVIOR_IDS,
  type BehaviorCauseKind,
  type BehaviorId,
} from "./behaviorDefinitions";
import type { LifeState } from "./lifeState";
import { motionDefinition, type MotionId } from "./motionManifest";
import type { CharacterMode } from "./protocol";

export const DECISION_REJECTION_REASONS = [
  "stale",
  "cause",
  "suspended",
  "reducedMotion",
  "unavailable",
  "cooldown",
  "energy",
  "modeSuppressed",
  "premise",
  "motionDebt",
  "commitment",
] as const;

export type DecisionRejectionReason = typeof DECISION_REJECTION_REASONS[number];

export interface DecisionTraceEntry {
  at: number;
  cause: BehaviorCauseKind;
  mode: CharacterMode;
  stateBefore: LifeState;
  eligible: readonly { id: BehaviorId; score: number }[];
  rejected: readonly { id: BehaviorId; reason: DecisionRejectionReason }[];
  selected: BehaviorId;
  motion: MotionId | null;
  motionDebt: number;
  outcome: "selected" | "completed" | "interrupted" | "unavailable";
}

const DEFAULT_CAPACITY = 64;
const MAXIMUM_CAPACITY = 256;
const MODES: readonly CharacterMode[] = [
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
];
const OUTCOMES: readonly DecisionTraceEntry["outcome"][] = [
  "selected",
  "completed",
  "interrupted",
  "unavailable",
];

export class DecisionTrace {
  private readonly capacity: number;
  private readonly buffer: Array<DecisionTraceEntry | undefined>;
  private size = 0;
  private nextIndex = 0;

  public constructor(capacity = DEFAULT_CAPACITY) {
    if (!Number.isInteger(capacity) || capacity < 1 || capacity > MAXIMUM_CAPACITY) {
      throw new Error(`Decision trace capacity must be an integer from 1 to ${MAXIMUM_CAPACITY}`);
    }
    this.capacity = capacity;
    this.buffer = new Array<DecisionTraceEntry | undefined>(capacity);
  }

  public push(entry: DecisionTraceEntry): void {
    this.buffer[this.nextIndex] = snapshot(entry);
    this.nextIndex = (this.nextIndex + 1) % this.capacity;
    this.size = Math.min(this.size + 1, this.capacity);
  }

  public entries(): readonly DecisionTraceEntry[] {
    const entries: DecisionTraceEntry[] = [];
    const oldestIndex = (this.nextIndex - this.size + this.capacity) % this.capacity;
    for (let offset = 0; offset < this.size; offset += 1) {
      entries.push(snapshot(this.buffer[(oldestIndex + offset) % this.capacity]!));
    }
    return Object.freeze(entries);
  }
}

function snapshot(entry: DecisionTraceEntry): DecisionTraceEntry {
  assertFinite(entry.at, "trace timestamp");
  assertOneOf(entry.cause, BEHAVIOR_CAUSE_KINDS, "behavior cause");
  assertOneOf(entry.mode, MODES, "character mode");
  assertOneOf(entry.selected, BEHAVIOR_IDS, "selected behavior");
  assertOneOf(entry.outcome, OUTCOMES, "trace outcome");
  assertFinite(entry.motionDebt, "motion debt");

  const stateBefore = Object.freeze({
    energy: finite(entry.stateBefore.energy, "state energy"),
    restlessness: finite(entry.stateBefore.restlessness, "state restlessness"),
    engagement: finite(entry.stateBefore.engagement, "state engagement"),
    valence: finite(entry.stateBefore.valence, "state valence"),
  });
  const eligible = Object.freeze(entry.eligible.map((candidate) => {
    assertOneOf(candidate.id, BEHAVIOR_IDS, "eligible behavior");
    return Object.freeze({
      id: candidate.id,
      score: finite(candidate.score, "eligible score"),
    });
  }));
  const rejected = Object.freeze(entry.rejected.map((candidate) => {
    assertOneOf(candidate.id, BEHAVIOR_IDS, "rejected behavior");
    if (!DECISION_REJECTION_REASONS.includes(candidate.reason)) {
      throw new Error("Invalid decision rejection reason");
    }
    return Object.freeze({ id: candidate.id, reason: candidate.reason });
  }));
  const motion = validatedMotion(entry.motion);

  return Object.freeze({
    at: entry.at,
    cause: entry.cause,
    mode: entry.mode,
    stateBefore,
    eligible,
    rejected,
    selected: entry.selected,
    motion,
    motionDebt: entry.motionDebt,
    outcome: entry.outcome,
  });
}

function validatedMotion(value: MotionId | null): MotionId | null {
  if (value === null) {
    return null;
  }
  if (typeof value !== "string") {
    throw new Error("Invalid trace motion ID");
  }
  return motionDefinition(value).id;
}

function finite(value: number, label: string): number {
  assertFinite(value, label);
  return value;
}

function assertFinite(value: number, label: string): void {
  if (typeof value !== "number" || !Number.isFinite(value)) {
    throw new Error(`${label} must be finite`);
  }
}

function assertOneOf<const T extends string>(
  value: unknown,
  values: readonly T[],
  label: string,
): asserts value is T {
  if (typeof value !== "string" || !values.includes(value as T)) {
    throw new Error(`Invalid ${label}`);
  }
}
