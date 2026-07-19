import { describe, expect, it } from "vitest";

import { AttentionController } from "./attentionController";
import { BEHAVIOR_DEFINITIONS, type BehaviorId } from "./behaviorDefinitions";
import {
  BehaviorDirector,
  type BehaviorClock,
  type BehaviorSink,
} from "./behaviorDirector";
import { DecisionTrace, type DecisionTraceEntry } from "./decisionTrace";
import type { LifeState } from "./lifeState";
import { motionDefinition, type MotionId } from "./motionManifest";
import type {
  CharacterEvent,
  CharacterSnapshot,
  EventImportance,
} from "./protocol";
import { SeededBehaviorRandom } from "./seededRandom";

const ZERO_PHYSIOLOGY = { blinkWeight: 0, vowelWeight: 0 } as const;
const STEP_MILLISECONDS = 250;

describe("deterministic behavior simulations", () => {
  it("meets neutral and sustained-working quiet targets without autonomous spectacle", () => {
    const neutral = simulateQuietSession({ seed: 17n, durationMilliseconds: 2 * 60 * 60_000 });
    const working = simulateQuietSession({
      seed: 17n,
      durationMilliseconds: 2 * 60 * 60_000,
      snapshot: { mode: "working", isStreaming: true },
    });

    expect(neutral.quietRatio).toBeGreaterThanOrEqual(0.80);
    expect(working.quietRatio).toBeGreaterThanOrEqual(0.95);
    for (const simulation of [neutral, working]) {
      expect(simulation.autonomousHighIntensityActs).toBe(0);
      expect(simulation.expiredBodyActs).toBe(0);
      expect(simulation.stateSamples.every(isBoundedLifeState)).toBe(true);
    }
  }, 15_000);

  it("keeps compressed semantic, interaction, dance, and replacement sessions causal", () => {
    const scenarios = [
      ["repeated success", repeatedSuccessScenario()],
      ["long success", longSuccessScenario()],
      ["repeated failure", repeatedFailureScenario()],
      ["persistent attention", persistentAttentionScenario()],
      ["pointer pressure", pointerPressureScenario()],
      ["explicit dance", explicitDanceScenario()],
      ["avatar replacement", avatarReplacementScenario()],
      ["optional asset failure", optionalAssetFailureScenario()],
    ] as const;

    for (const [name, simulation] of scenarios) {
      expect(simulation.autonomousHighIntensityActs, name).toBe(0);
      expect(simulation.expiredBodyActs, name).toBe(0);
      expect(simulation.stateSamples.every(isBoundedLifeState), name).toBe(true);
      expect(simulation.maximumMotionDebt, name).toBeLessThanOrEqual(1);
      expect(simulation.cooldownViolations, name).toBe(0);
    }
    expect(scenarios.every(([, { selectedMotions }]) => selectedMotions.length > 0)).toBe(true);
  });

  it("drops expired work and never creates or performs an act while suspended", () => {
    const simulation = new Simulation({ seed: 71n, holdPlayback: true });
    simulation.dispatch("explicitCelebration", "normal", { dance: "arms" });
    simulation.advance(500);
    expect(simulation.pendingPlayCount).toBe(1);

    simulation.dispatch("turnCompleted", "normal", { completion: "celebrationSnake" });
    simulation.advance(20_000);
    const playsBeforeExpiredRelease = simulation.metrics.selectedMotions.length;
    simulation.finishOldestPlayback();
    simulation.advance(4_000);
    simulation.metrics.expiredBodyActs +=
      simulation.metrics.selectedMotions.length - playsBeforeExpiredRelease;
    expect(simulation.metrics.expiredBodyActs).toBe(0);

    simulation.dispatch("turnCompleted", "attention", { completion: "celebrationArms" });
    simulation.advance(500);
    expect(simulation.director.readDebugState().activeBehavior).not.toBeNull();
    const beforeSuspend = simulation.director.readDebugState();
    simulation.director.suspend(simulation.clock.now);
    const traceCount = simulation.trace.entries().length;
    const playCount = simulation.metrics.selectedMotions.length;
    expect(simulation.pendingPlayCount).toBe(0);
    simulation.dispatch("turnCompleted", "normal", { completion: "celebrationArms" });
    simulation.clock.now += 5 * 60_000;
    simulation.director.tick(60, ZERO_PHYSIOLOGY);

    expect(simulation.trace.entries()).toHaveLength(traceCount);
    expect(simulation.metrics.selectedMotions).toHaveLength(playCount);
    expect(simulation.director.readDebugState().activeBehavior).toBeNull();

    simulation.director.resume(simulation.clock.now);
    const afterResume = simulation.director.readDebugState();
    simulation.director.tick(0, ZERO_PHYSIOLOGY);

    expect(simulation.metrics.selectedMotions).toHaveLength(playCount);
    expect(simulation.trace.entries()).toHaveLength(traceCount);
    expect(afterResume.motionDebt).toBeLessThanOrEqual(beforeSuspend.motionDebt);
    expect(afterResume.motionDebt).toBe(0);
    expect(afterResume.lifeState.valence).toBeCloseTo(
      beforeSuspend.lifeState.valence * Math.exp(-0.04 * 60),
      10,
    );
    expect(isBoundedLifeState(afterResume.lifeState)).toBe(true);
  });

  it("selects only reduced-motion-safe clips under every pressure source", () => {
    const reduced = reducedMotionScenario();

    expect(reduced.selectedMotions.every(isReducedMotionSafe)).toBe(true);
    expect(reduced.autonomousHighIntensityActs).toBe(0);
    expect(reduced.expiredBodyActs).toBe(0);
    expect(reduced.stateSamples.every(isBoundedLifeState)).toBe(true);
  });

  it("returns bounded, detached, read-only development diagnostics", () => {
    const simulation = new Simulation({ seed: 101n });
    simulation.dispatch("turnCompleted", "normal", { completion: "standard" });
    simulation.advance(2_000);

    const debug = simulation.director.readDebugState();
    const traceEntry = debug.lastDecision;
    expect(Object.isFrozen(debug)).toBe(true);
    expect(Object.isFrozen(debug.lifeState)).toBe(true);
    expect(traceEntry).not.toBeNull();
    expect(Object.isFrozen(traceEntry)).toBe(true);
    expect(() => {
      (debug.lifeState as { energy: number }).energy = 99;
    }).toThrow();
    expect(simulation.director.lifeState.energy).toBeLessThanOrEqual(1);
  });
});

interface SimulationMetrics {
  quietRatio: number;
  autonomousHighIntensityActs: number;
  expiredBodyActs: number;
  stateSamples: LifeState[];
  selectedMotions: MotionId[];
  maximumMotionDebt: number;
  cooldownViolations: number;
}

interface PendingPlayback {
  requestedAt: number;
  motion: MotionId;
  completion(result: "finished" | "unavailable"): void;
}

class Simulation {
  public readonly clock: BehaviorClock & { now: number } = {
    now: 0,
    nowMilliseconds() { return this.now; },
  };
  public readonly trace = new DecisionTrace(256);
  public readonly director: BehaviorDirector;
  public readonly metrics: SimulationMetrics = {
    quietRatio: 1,
    autonomousHighIntensityActs: 0,
    expiredBodyActs: 0,
    stateSamples: [],
    selectedMotions: [],
    maximumMotionDebt: 0,
    cooldownViolations: 0,
  };
  private readonly pendingPlaybacks: PendingPlayback[] = [];
  private readonly canceledPlaybacks: PendingPlayback[] = [];
  private readonly unavailableMotions: ReadonlySet<MotionId>;
  private readonly knownUnavailableMotions = new Set<MotionId>();
  private readonly holdPlayback: boolean;
  private revision = 1n;
  private sequence = 0n;
  private snapshot: CharacterSnapshot;
  private quietSamples = 0;
  private totalSamples = 0;

  public constructor(options: {
    seed: bigint;
    snapshot?: Partial<CharacterSnapshot>;
    unavailableMotions?: ReadonlySet<MotionId>;
    holdPlayback?: boolean;
  }) {
    this.unavailableMotions = options.unavailableMotions ?? new Set();
    this.holdPlayback = options.holdPlayback ?? false;
    this.snapshot = snapshot(this.revision, options.seed, options.snapshot);
    const sink: BehaviorSink = {
      applyPresentation: () => undefined,
      applyPhysiology: () => undefined,
      cancelFullBody: () => {
        this.canceledPlaybacks.push(...this.pendingPlaybacks.splice(0));
      },
      playFullBody: (request, completion) => {
        this.metrics.selectedMotions.push(request.motion);
        this.pendingPlaybacks.push({
          requestedAt: this.clock.now,
          motion: request.motion,
          completion,
        });
      },
    };
    this.director = new BehaviorDirector(
      sink,
      new AttentionController(),
      {
        clock: this.clock,
        random: new SeededBehaviorRandom(options.seed),
        definitions: BEHAVIOR_DEFINITIONS,
        isMotionAvailable: (id) => !this.knownUnavailableMotions.has(id),
        trace: this.trace,
      },
    );
    this.director.setSnapshot(this.snapshot);
    this.sample();
  }

  public get pendingPlayCount(): number {
    return this.pendingPlaybacks.length;
  }

  public setSnapshot(overrides: Partial<CharacterSnapshot>): void {
    this.revision += 1n;
    this.snapshot = snapshot(this.revision, this.snapshot.temperament.seed, {
      ...this.snapshot,
      ...overrides,
      revision: this.revision,
    });
    this.director.setSnapshot(this.snapshot);
  }

  public dispatch(
    kind: CharacterEvent["kind"],
    importance: EventImportance = "normal",
    details: Record<string, unknown> = {},
  ): void {
    this.sequence += 1n;
    this.director.dispatchEvent({
      protocolVersion: 3,
      sequence: this.sequence,
      importance,
      kind,
      ...details,
    } as CharacterEvent);
  }

  public pointer(x: number, y: number): void {
    this.director.setPointer({ x, y });
  }

  public advance(milliseconds: number): void {
    const target = this.clock.now + milliseconds;
    while (this.clock.now < target) {
      const elapsed = Math.min(STEP_MILLISECONDS, target - this.clock.now);
      this.clock.now += elapsed;
      this.completeReadyPlayback();
      this.director.tick(elapsed / 1_000, ZERO_PHYSIOLOGY);
      this.sample();
    }
  }

  public finishOldestPlayback(): void {
    const playback = this.pendingPlaybacks.shift() ?? this.canceledPlaybacks.shift();
    playback?.completion("finished");
  }

  public finish(): SimulationMetrics {
    const selected = selectedTraceEntries(this.trace.entries());
    this.metrics.quietRatio = this.totalSamples === 0
      ? 1
      : this.quietSamples / this.totalSamples;
    this.metrics.autonomousHighIntensityActs = selected.filter((entry) =>
      (entry.cause === "drive" || entry.cause === "mode") &&
      entry.motion !== null && motionDefinition(entry.motion).intensity >= 0.75
    ).length;
    this.metrics.cooldownViolations = cooldownViolationCount(this.trace.entries());
    return this.metrics;
  }

  private completeReadyPlayback(): void {
    if (this.holdPlayback) {
      return;
    }
    const playback = this.pendingPlaybacks[0];
    if (playback === undefined || this.clock.now - playback.requestedAt < 750) {
      return;
    }
    this.pendingPlaybacks.shift();
    const unavailable = this.unavailableMotions.has(playback.motion);
    if (unavailable) {
      this.knownUnavailableMotions.add(playback.motion);
    }
    playback.completion(unavailable ? "unavailable" : "finished");
  }

  private sample(): void {
    const debug = this.director.readDebugState();
    this.totalSamples += 1;
    if (debug.activeBehavior === null) {
      this.quietSamples += 1;
    }
    this.metrics.stateSamples.push(debug.lifeState);
    this.metrics.maximumMotionDebt = Math.max(
      this.metrics.maximumMotionDebt,
      debug.motionDebt,
    );
  }
}

function simulateQuietSession(options: {
  seed: bigint;
  durationMilliseconds: number;
  snapshot?: Partial<CharacterSnapshot>;
}): SimulationMetrics {
  const simulation = new Simulation(options);
  simulation.advance(options.durationMilliseconds);
  return simulation.finish();
}

function repeatedSuccessScenario(): SimulationMetrics {
  const simulation = new Simulation({ seed: 23n });
  for (let index = 0; index < 90; index += 1) {
    simulation.dispatch("turnCompleted", "normal", { completion: "standard" });
    simulation.advance(20_000);
  }
  return simulation.finish();
}

function longSuccessScenario(): SimulationMetrics {
  const simulation = new Simulation({
    seed: 29n,
    snapshot: { mode: "working", isStreaming: true },
  });
  simulation.advance(90 * 60_000);
  simulation.setSnapshot({ mode: "ready", isStreaming: false });
  simulation.dispatch("turnCompleted", "attention", { completion: "celebrationArms" });
  simulation.advance(30_000);
  return simulation.finish();
}

function repeatedFailureScenario(): SimulationMetrics {
  const simulation = new Simulation({ seed: 31n });
  for (let index = 0; index < 60; index += 1) {
    simulation.dispatch("turnFailed", index % 10 === 0 ? "critical" : "normal");
    simulation.advance(30_000);
  }
  return simulation.finish();
}

function persistentAttentionScenario(): SimulationMetrics {
  const simulation = new Simulation({
    seed: 37n,
    snapshot: { mode: "needsApproval", panelSide: "right" },
  });
  for (let index = 0; index < 60; index += 1) {
    simulation.dispatch("requestArrived", "attention");
    simulation.advance(30_000);
  }
  return simulation.finish();
}

function pointerPressureScenario(): SimulationMetrics {
  const simulation = new Simulation({ seed: 41n });
  for (let index = 0; index < 1_200; index += 1) {
    const left = index % 2 === 0;
    simulation.pointer(left ? 0.1 : 0.9, left ? 0.2 : 0.6);
    simulation.advance(1_000);
  }
  return simulation.finish();
}

function explicitDanceScenario(): SimulationMetrics {
  const simulation = new Simulation({ seed: 43n });
  simulation.setSnapshot({ dancing: true });
  simulation.advance(3 * 60_000);
  simulation.setSnapshot({ dancing: false });
  simulation.dispatch("explicitCelebration", "normal", { dance: "snake" });
  simulation.advance(30_000);
  return simulation.finish();
}

function avatarReplacementScenario(): SimulationMetrics {
  const simulation = new Simulation({ seed: 47n, holdPlayback: true });
  simulation.dispatch("turnCompleted", "attention", { completion: "celebrationArms" });
  simulation.advance(500);
  simulation.setSnapshot({ avatar: "male" });
  simulation.finishOldestPlayback();
  simulation.dispatch("turnFailed", "normal");
  simulation.advance(1_000);
  simulation.finishOldestPlayback();
  simulation.advance(4_000);
  return simulation.finish();
}

function optionalAssetFailureScenario(): SimulationMetrics {
  const unavailable = new Set<MotionId>(["nod"]);
  const simulation = new Simulation({
    seed: 53n,
    unavailableMotions: unavailable,
  });
  for (let index = 0; index < 30; index += 1) {
    simulation.dispatch("turnCompleted", "normal", { completion: "standard" });
    simulation.advance(20_000);
  }
  return simulation.finish();
}

function reducedMotionScenario(): SimulationMetrics {
  const simulation = new Simulation({
    seed: 59n,
    snapshot: { reducedMotion: true },
  });
  simulation.setSnapshot({ dancing: true });
  for (let index = 0; index < 90; index += 1) {
    simulation.dispatch(
      index % 3 === 0 ? "explicitCelebration" : "turnCompleted",
      index % 10 === 0 ? "critical" : "normal",
      index % 3 === 0 ? { dance: "arms" } : { completion: "celebrationSnake" },
    );
    simulation.pointer(index % 2 === 0 ? 0.3 : 0.7, 0.4);
    simulation.advance(10_000);
  }
  return simulation.finish();
}

function selectedTraceEntries(
  entries: readonly DecisionTraceEntry[],
): readonly DecisionTraceEntry[] {
  return entries.filter(({ outcome, selected }) =>
    outcome === "selected" && selected !== "quietPresence");
}

function cooldownViolationCount(entries: readonly DecisionTraceEntry[]): number {
  const lastSelected = new Map<BehaviorId, number>();
  let violations = 0;
  for (const entry of entries) {
    if (entry.outcome !== "completed" || entry.selected === "quietPresence") {
      continue;
    }
    const definition = BEHAVIOR_DEFINITIONS.find(({ id }) => id === entry.selected);
    if (definition === undefined || definition.cooldownMilliseconds === 0) {
      continue;
    }
    const previous = lastSelected.get(entry.selected);
    if (
      previous !== undefined &&
      entry.at > previous &&
      entry.at - previous < definition.cooldownMilliseconds &&
      entry.cause !== "recovery" &&
      entry.cause !== "explicit"
    ) {
      violations += 1;
    }
    lastSelected.set(entry.selected, entry.at);
  }
  return violations;
}

function isReducedMotionSafe(id: MotionId): boolean {
  return motionDefinition(id).reducedMotionSafe;
}

function isBoundedLifeState(state: LifeState): boolean {
  return Number.isFinite(state.energy) && state.energy >= 0 && state.energy <= 1 &&
    Number.isFinite(state.restlessness) && state.restlessness >= 0 && state.restlessness <= 1 &&
    Number.isFinite(state.engagement) && state.engagement >= 0 && state.engagement <= 1 &&
    Number.isFinite(state.valence) && state.valence >= -1 && state.valence <= 1;
}

function snapshot(
  revision: bigint,
  seed: bigint,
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
    temperament: {
      vitality: 0.41,
      curiosity: 0.47,
      sociability: 0.53,
      expressiveness: 0.59,
      seed,
    },
    ...overrides,
  };
}
