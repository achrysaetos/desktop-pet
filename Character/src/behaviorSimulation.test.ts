import { describe, expect, it } from "vitest";

import { AttentionController } from "./attentionController";
import {
  BEHAVIOR_DEFINITIONS,
  type BehaviorCauseKind,
  type BehaviorDefinition,
  type BehaviorId,
} from "./behaviorDefinitions";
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
const REPRESENTATIVE_PLAYBACK_MILLISECONDS = {
  idle: 6_000,
  gesture: 3_792,
  dance: 15_250,
} as const;
const AUTHORED_WORK_PLAYBACK_MILLISECONDS: ReadonlyMap<MotionId, number> = new Map([
  ["talking", 5_167],
  ["v2_looking", 4_833],
  ["v2_looking_down", 4_750],
  ["v2_plotting", 3_292],
  ["v2_talking", 5_167],
  ["v2_thinking", 4_208],
]);

describe("deterministic behavior simulations", () => {
  it("meets neutral and sustained-working quiet targets without autonomous spectacle", () => {
    const neutral = simulateQuietSession({ seed: 17n, durationMilliseconds: 2 * 60 * 60_000 });
    const workingSimulation = new Simulation({
      seed: 17n,
      snapshot: { mode: "working", isStreaming: true },
    });
    workingSimulation.advance(2 * 60 * 60_000);
    const working = workingSimulation.finish();
    const secondHourGestures = workingSimulation.bodyStarts.filter(({ behavior, startedAt }) =>
      startedAt >= 60 * 60_000 && ["think", "speakGesture"].includes(behavior)
    );

    expect(neutral.quietRatio).toBeGreaterThanOrEqual(0.80);
    expect(working.quietRatio).toBeGreaterThanOrEqual(0.95);
    expect(working.selectedMotions.length).toBeGreaterThan(0);
    expect(secondHourGestures.length).toBeGreaterThan(0);
    expect(working.selectedMotions.every((motion) =>
      ["cognitive", "speak"].includes(motionDefinition(motion).family)
    )).toBe(true);
    for (const simulation of [neutral, working]) {
      expect(simulation.autonomousHighIntensityActs).toBe(0);
      expect(simulation.expiredBodyActs).toBe(0);
      expect(simulation.stateSamples.every(isBoundedLifeState)).toBe(true);
    }
  }, 15_000);

  it("keeps compressed semantic and dance sessions causal", () => {
    const scenarios = [
      ["repeated success", repeatedSuccessScenario()],
      ["long success", longSuccessScenario()],
      ["repeated failure", repeatedFailureScenario()],
      ["persistent attention", persistentAttentionScenario()],
      ["explicit dance", explicitDanceScenario()],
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

  it("turns personal-region pointer pressure into an observed interaction act", () => {
    const simulation = pointerPressureScenario();
    const interactionStarts = simulation.bodyStarts.filter(({ cause }) =>
      cause === "interaction");

    expect(interactionStarts.length).toBeGreaterThan(0);
    expect(simulation.observedDecisions.some(({ entry }) =>
      entry.cause === "interaction" &&
      entry.outcome === "selected" &&
      entry.selected !== "quietPresence"
    )).toBe(true);
    const metrics = simulation.finish();
    expect(metrics.autonomousHighIntensityActs).toBe(0);
    expect(metrics.expiredBodyActs).toBe(0);
    expect(metrics.cooldownViolations).toBe(0);
  });

  it("ignores an in-flight body completion after avatar replacement", () => {
    const scenario = avatarReplacementScenario();

    expect(scenario.inFlight.generation).toBeGreaterThan(0);
    expect(scenario.inFlight.result).toBe("finished");
    expect(scenario.simulation.completedSequences).toEqual([]);
    expect(scenario.afterStale).toEqual(scenario.beforeStale);
    expect(scenario.decisionsAfterStale).toBe(scenario.decisionsBeforeStale);
    expect(scenario.simulation.finish().expiredBodyActs).toBe(0);
  });

  it("marks an optional motion unavailable once and never retries it", () => {
    const simulation = optionalAssetFailureScenario();
    const nodAttempts = simulation.bodyStarts.filter(({ motion }) => motion === "nod");

    expect(nodAttempts).toHaveLength(1);
    expect(nodAttempts[0]!.result).toBe("unavailable");
    const fallbackAttempts = simulation.bodyStarts.filter(({ generation }) =>
      generation === nodAttempts[0]!.generation);
    expect(fallbackAttempts.map(({ motion, result }) => ({ motion, result }))).toEqual([
      { motion: "nod", result: "unavailable" },
      { motion: "v2_acknowledging", result: "finished" },
    ]);
    expect(fallbackAttempts[1]!.eventSequence).toBe(nodAttempts[0]!.eventSequence);
    expect(fallbackAttempts[1]!.causeReceivedAt).toBe(nodAttempts[0]!.causeReceivedAt);
    expect(simulation.observedDecisions.filter(({ entry }) =>
      entry.motion === "nod" && entry.outcome === "unavailable"
    )).toHaveLength(1);
    expect(simulation.completedSequences).toEqual(
      Array.from({ length: 9 }, (_, index) => BigInt(index + 1)),
    );
    expect(simulation.finish().expiredBodyActs).toBe(0);
  });

  it("drops expired work and never creates or performs an act while suspended", () => {
    const simulation = new Simulation({ seed: 71n, holdPlayback: true });
    simulation.dispatch("explicitCelebration", "normal", { dance: "arms" });
    simulation.advance(500);
    expect(simulation.pendingPlayCount).toBe(1);

    const queuedAt = simulation.clock.now;
    const activeBeforeQueue = simulation.director.readDebugState().activeBehavior;
    const decisionsBeforeQueue = simulation.observedDecisions.length;
    const startsBeforeQueue = simulation.bodyStarts.length;
    expect(activeBeforeQueue).not.toBeNull();
    expect(behaviorDefinition(activeBeforeQueue!).interruption).toBe("finishPerform");
    simulation.dispatch("turnCompleted", "normal", { completion: "celebrationSnake" });
    expect(simulation.observedDecisions).toHaveLength(decisionsBeforeQueue);
    expect(simulation.bodyStarts).toHaveLength(startsBeforeQueue);
    simulation.advance(20_000);
    expect(simulation.clock.now - queuedAt).toBeGreaterThan(Math.max(
      behaviorDefinition("acknowledge").maximumAgeMilliseconds,
      behaviorDefinition("celebrate").maximumAgeMilliseconds,
      behaviorDefinition("quietPresence").maximumAgeMilliseconds,
    ));
    simulation.finishOldestPlayback();
    simulation.advance(4_000);
    const expiredCauseStarts = simulation.bodyStarts.filter((start) =>
      start.causeReceivedAt === queuedAt &&
      start.startedAt - start.causeReceivedAt > start.maximumAgeMilliseconds
    );
    expect(expiredCauseStarts).toEqual([]);
    expect(simulation.finish().expiredBodyActs).toBe(0);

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

  it("retains early body-policy evidence beyond the bounded trace horizon", () => {
    const observations: BodyStartObservation[] = [
      {
        startedAt: 0,
        motion: "arms_dance",
        generation: 1,
        behavior: "greet",
        family: "social",
        cause: "mode",
        causeReceivedAt: null,
        eventSequence: null,
        maximumAgeMilliseconds: 15_000,
        cooldownMilliseconds: 600_000,
        intensity: motionDefinition("arms_dance").intensity,
        previousFamilyCompletionAt: null,
        result: "finished",
        completedAt: 750,
      },
      {
        startedAt: 9_000,
        motion: "nod",
        generation: 2,
        behavior: "acknowledge",
        family: "acknowledge",
        cause: "event",
        causeReceivedAt: 0,
        eventSequence: 1n,
        maximumAgeMilliseconds: 8_000,
        cooldownMilliseconds: 5_000,
        intensity: motionDefinition("nod").intensity,
        previousFamilyCompletionAt: null,
        result: "finished",
        completedAt: 9_750,
      },
      {
        startedAt: 20_000,
        motion: "nod",
        generation: 3,
        behavior: "acknowledge",
        family: "acknowledge",
        cause: "event",
        causeReceivedAt: 20_000,
        eventSequence: 2n,
        maximumAgeMilliseconds: 8_000,
        cooldownMilliseconds: 5_000,
        intensity: motionDefinition("nod").intensity,
        previousFamilyCompletionAt: 9_750,
        result: "finished",
        completedAt: 20_750,
      },
      {
        startedAt: 21_000,
        motion: "nod",
        generation: 4,
        behavior: "acknowledge",
        family: "acknowledge",
        cause: "event",
        causeReceivedAt: 21_000,
        eventSequence: 3n,
        maximumAgeMilliseconds: 8_000,
        cooldownMilliseconds: 5_000,
        intensity: motionDefinition("nod").intensity,
        previousFamilyCompletionAt: 20_750,
        result: "finished",
        completedAt: 21_750,
      },
      ...Array.from({ length: 300 }, (_, index): BodyStartObservation => ({
        startedAt: 100_000 + index * 10_000,
        motion: "nod",
        generation: 5 + index,
        behavior: "acknowledge",
        family: "acknowledge",
        cause: "explicit",
        causeReceivedAt: 100_000 + index * 10_000,
        eventSequence: BigInt(4 + index),
        maximumAgeMilliseconds: 8_000,
        cooldownMilliseconds: 5_000,
        intensity: motionDefinition("nod").intensity,
        previousFamilyCompletionAt: index === 0
          ? 21_750
          : 100_750 + (index - 1) * 10_000,
        result: "finished",
        completedAt: 100_750 + index * 10_000,
      })),
    ];

    const metrics = summarizeBodyStarts(observations);

    expect(observations.length).toBeGreaterThan(256);
    expect(metrics.autonomousHighIntensityActs).toBe(1);
    expect(metrics.expiredBodyActs).toBe(1);
    expect(metrics.cooldownViolations).toBe(1);

    const fullHorizon = new Simulation({ seed: 131n });
    for (let index = 0; index < 300; index += 1) {
      fullHorizon.dispatch("turnFailed", "critical");
      fullHorizon.advance(6_000);
    }
    const fullHorizonMetrics = fullHorizon.finish();
    expect(fullHorizon.bodyStarts.length).toBeGreaterThan(256);
    expect(fullHorizon.trace.entries()).toHaveLength(256);
    expect(fullHorizonMetrics.autonomousHighIntensityActs).toBe(0);
    expect(fullHorizonMetrics.expiredBodyActs).toBe(0);
    expect(fullHorizonMetrics.cooldownViolations).toBe(0);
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
  playbackMilliseconds: number;
  motion: MotionId;
  completion(result: "finished" | "unavailable"): void;
}

interface CauseOrigin {
  cause: BehaviorCauseKind;
  receivedAt: number;
  sequence: bigint;
  strength: number;
}

interface ObservedDecision {
  entry: DecisionTraceEntry;
  origin: CauseOrigin | null;
}

interface BodyStartObservation {
  startedAt: number;
  motion: MotionId;
  generation: number;
  behavior: BehaviorId;
  family: string;
  cause: BehaviorCauseKind;
  causeReceivedAt: number | null;
  eventSequence: bigint | null;
  maximumAgeMilliseconds: number;
  cooldownMilliseconds: number;
  intensity: number;
  previousFamilyCompletionAt: number | null;
  result: "finished" | "unavailable" | null;
  completedAt: number | null;
}

class ObservingDecisionTrace extends DecisionTrace {
  public constructor(
    capacity: number,
    private readonly observe: (entry: DecisionTraceEntry) => void,
  ) {
    super(capacity);
  }

  public override push(entry: DecisionTraceEntry): void {
    super.push(entry);
    this.observe(this.entries().at(-1)!);
  }
}

class Simulation {
  public readonly clock: BehaviorClock & { now: number } = {
    now: 0,
    nowMilliseconds() { return this.now; },
  };
  public readonly trace: DecisionTrace;
  public readonly director: BehaviorDirector;
  public readonly bodyStarts: BodyStartObservation[] = [];
  public readonly completedSequences: bigint[] = [];
  public readonly observedDecisions: ObservedDecision[] = [];
  public readonly metrics: Pick<
    SimulationMetrics,
    "stateSamples" | "selectedMotions" | "maximumMotionDebt"
  > = {
    stateSamples: [],
    selectedMotions: [],
    maximumMotionDebt: 0,
  };
  private readonly pendingPlaybacks: PendingPlayback[] = [];
  private readonly canceledPlaybacks: PendingPlayback[] = [];
  private readonly unavailableMotions: ReadonlySet<MotionId>;
  private readonly knownUnavailableMotions = new Set<MotionId>();
  private readonly holdPlayback: boolean;
  private readonly definitionById: ReadonlyMap<BehaviorId, BehaviorDefinition>;
  private readonly lastCompletedByFamily = new Map<string, number>();
  private currentOrigin: CauseOrigin | null = null;
  private latestSelected: ObservedDecision | null = null;
  private pendingOrigin: CauseOrigin | null = null;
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
    definitions?: readonly BehaviorDefinition[];
  }) {
    const definitions = options.definitions ?? BEHAVIOR_DEFINITIONS;
    this.unavailableMotions = options.unavailableMotions ?? new Set();
    this.holdPlayback = options.holdPlayback ?? false;
    this.definitionById = new Map(definitions.map((definition) => [
      definition.id,
      definition,
    ]));
    this.trace = new ObservingDecisionTrace(256, (entry) => this.observeDecision(entry));
    this.snapshot = snapshot(this.revision, options.seed, options.snapshot);
    const sink: BehaviorSink = {
      applyPresentation: () => undefined,
      applyPhysiology: () => undefined,
      cancelFullBody: () => {
        this.canceledPlaybacks.push(...this.pendingPlaybacks.splice(0));
      },
      playFullBody: (request, completion) => {
        const debug = this.director.readDebugState();
        const behavior = debug.activeBehavior;
        const decision = this.latestSelected;
        if (
          behavior === null ||
          decision === null ||
          decision.entry.selected !== behavior ||
          decision.entry.motion !== request.motion
        ) {
          throw new Error("Body start must match the active selected decision");
        }
        const definition = this.definitionById.get(behavior);
        if (definition === undefined) {
          throw new Error(`Missing behavior definition for ${behavior}`);
        }
        const priorGenerationStart = [...this.bodyStarts]
          .reverse()
          .find(({ generation }) => generation === request.generation);
        const observation: BodyStartObservation = {
          startedAt: this.clock.now,
          motion: request.motion,
          generation: request.generation,
          behavior,
          family: definition.family,
          cause: decision.entry.cause,
          causeReceivedAt: decision.origin?.receivedAt ??
            priorGenerationStart?.causeReceivedAt ?? null,
          eventSequence: decision.origin?.sequence ??
            priorGenerationStart?.eventSequence ?? null,
          maximumAgeMilliseconds: definition.maximumAgeMilliseconds,
          cooldownMilliseconds: definition.cooldownMilliseconds,
          intensity: motionDefinition(request.motion).intensity,
          previousFamilyCompletionAt:
            this.lastCompletedByFamily.get(definition.family) ?? null,
          result: null,
          completedAt: null,
        };
        this.bodyStarts.push(observation);
        this.metrics.selectedMotions.push(request.motion);
        this.pendingPlaybacks.push({
          requestedAt: this.clock.now,
          playbackMilliseconds: simulationPlaybackMilliseconds(request.motion),
          motion: request.motion,
          completion: (result) => {
            observation.result = result;
            observation.completedAt = this.clock.now;
            completion(result);
          },
        });
      },
    };
    this.director = new BehaviorDirector(
      sink,
      new AttentionController(),
      {
        clock: this.clock,
        random: new SeededBehaviorRandom(options.seed),
        definitions,
        isMotionAvailable: (id) => !this.knownUnavailableMotions.has(id),
        trace: this.trace,
      },
      (sequence) => this.completedSequences.push(sequence),
    );
    this.director.setSnapshot(this.snapshot);
    this.sample();
  }

  public get pendingPlayCount(): number {
    return this.pendingPlaybacks.length;
  }

  public setSnapshot(overrides: Partial<CharacterSnapshot>): void {
    const avatarChanged = overrides.avatar !== undefined &&
      overrides.avatar !== this.snapshot.avatar;
    this.revision += 1n;
    this.snapshot = snapshot(this.revision, this.snapshot.temperament.seed, {
      ...this.snapshot,
      ...overrides,
      revision: this.revision,
    });
    this.director.setSnapshot(this.snapshot);
    if (avatarChanged) {
      this.pendingOrigin = null;
    }
  }

  public dispatch(
    kind: CharacterEvent["kind"],
    importance: EventImportance = "normal",
    details: Record<string, unknown> = {},
  ): void {
    this.sequence += 1n;
    const observedBefore = this.observedDecisions.length;
    const origin: CauseOrigin = {
      cause: causeForEventKind(kind),
      receivedAt: this.clock.now,
      sequence: this.sequence,
      strength: causeStrength(kind, importance),
    };
    this.currentOrigin = origin;
    this.director.dispatchEvent({
      protocolVersion: 3,
      sequence: this.sequence,
      importance,
      kind,
      ...details,
    } as CharacterEvent);
    this.currentOrigin = null;
    const selectedImmediately = this.observedDecisions
      .slice(observedBefore)
      .some(({ entry }) => entry.outcome === "selected");
    if (
      !selectedImmediately &&
      this.director.hasActiveBehavior &&
      (this.pendingOrigin === null || origin.strength >= this.pendingOrigin.strength)
    ) {
      this.pendingOrigin = origin;
    }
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
      if (!this.director.hasActiveBehavior) {
        this.pendingOrigin = null;
      }
      this.sample();
    }
  }

  public finishOldestPlayback(): void {
    const playback = this.pendingPlaybacks.shift() ?? this.canceledPlaybacks.shift();
    playback?.completion("finished");
  }

  public finish(): SimulationMetrics {
    const quietRatio = this.totalSamples === 0
      ? 1
      : this.quietSamples / this.totalSamples;
    const bodyMetrics = summarizeBodyStarts(this.bodyStarts);
    return {
      quietRatio,
      ...bodyMetrics,
      stateSamples: this.metrics.stateSamples,
      selectedMotions: this.metrics.selectedMotions,
      maximumMotionDebt: this.metrics.maximumMotionDebt,
    };
  }

  private observeDecision(entry: DecisionTraceEntry): void {
    let origin: CauseOrigin | null = null;
    if (entry.outcome === "selected") {
      if (this.currentOrigin?.cause === entry.cause) {
        origin = this.currentOrigin;
      } else if (this.pendingOrigin?.cause === entry.cause) {
        origin = this.pendingOrigin;
        this.pendingOrigin = null;
      }
    }
    const observation = { entry, origin };
    this.observedDecisions.push(observation);
    if (entry.outcome === "selected") {
      this.latestSelected = observation;
    } else if (entry.outcome === "completed" && entry.selected !== "quietPresence") {
      const definition = this.definitionById.get(entry.selected);
      if (definition !== undefined) {
        this.lastCompletedByFamily.set(definition.family, entry.at);
      }
    }
  }

  private completeReadyPlayback(): void {
    if (this.holdPlayback) {
      return;
    }
    const playback = this.pendingPlaybacks[0];
    if (
      playback === undefined ||
      this.clock.now - playback.requestedAt < playback.playbackMilliseconds
    ) {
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

function simulationPlaybackMilliseconds(motion: MotionId): number {
  return AUTHORED_WORK_PLAYBACK_MILLISECONDS.get(motion) ??
    REPRESENTATIVE_PLAYBACK_MILLISECONDS[motionDefinition(motion).role];
}

function causeForEventKind(kind: CharacterEvent["kind"]): BehaviorCauseKind {
  switch (kind) {
    case "turnInterrupted":
    case "turnFailed":
      return "recovery";
    case "explicitCelebration":
      return "explicit";
    case "requestArrived":
    case "turnCompleted":
      return "event";
  }
}

function causeStrength(
  kind: CharacterEvent["kind"],
  importance: EventImportance,
): number {
  const base = importance === "critical"
    ? 4
    : importance === "attention"
      ? 3
      : importance === "normal"
        ? 2.5
        : 1.5;
  if (kind === "turnInterrupted" || kind === "turnFailed") {
    return importance === "critical" || importance === "attention" ? base : 1.5;
  }
  return kind === "explicitCelebration" ? Math.max(2.5, base) : base;
}

function summarizeBodyStarts(
  starts: readonly BodyStartObservation[],
): Pick<
  SimulationMetrics,
  "autonomousHighIntensityActs" | "expiredBodyActs" | "cooldownViolations"
> {
  let autonomousHighIntensityActs = 0;
  let expiredBodyActs = 0;
  let cooldownViolations = 0;
  for (const start of starts) {
    if (
      (start.cause === "drive" || start.cause === "mode") &&
      start.intensity >= 0.75
    ) {
      autonomousHighIntensityActs += 1;
    }
    if (
      start.causeReceivedAt !== null &&
      start.startedAt - start.causeReceivedAt > start.maximumAgeMilliseconds
    ) {
      expiredBodyActs += 1;
    }

    const previousCompletion = start.previousFamilyCompletionAt;
    if (
      previousCompletion !== null &&
      start.startedAt >= previousCompletion &&
      start.startedAt - previousCompletion < start.cooldownMilliseconds &&
      start.cause !== "recovery" &&
      start.cause !== "explicit"
    ) {
      cooldownViolations += 1;
    }
  }

  return { autonomousHighIntensityActs, expiredBodyActs, cooldownViolations };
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

function pointerPressureScenario(): Simulation {
  const simulation = new Simulation({ seed: 41n });
  for (let index = 0; index < 240; index += 1) {
    simulation.pointer(0.05, 0.9);
    simulation.advance(1_000);
    simulation.pointer(0.5, 0.35);
    simulation.advance(4_000);
  }
  return simulation;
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

function avatarReplacementScenario(): {
  simulation: Simulation;
  inFlight: BodyStartObservation;
  beforeStale: ReturnType<BehaviorDirector["readDebugState"]>;
  afterStale: ReturnType<BehaviorDirector["readDebugState"]>;
  decisionsBeforeStale: number;
  decisionsAfterStale: number;
} {
  const simulation = new Simulation({ seed: 47n, holdPlayback: true });
  simulation.dispatch("turnCompleted", "attention", { completion: "celebrationArms" });
  simulation.advance(500);
  const inFlight = simulation.bodyStarts.at(-1);
  if (inFlight === undefined) {
    throw new Error("Avatar replacement scenario requires an in-flight body act");
  }
  simulation.setSnapshot({ avatar: "male" });
  const beforeStale = simulation.director.readDebugState();
  const decisionsBeforeStale = simulation.observedDecisions.length;
  simulation.finishOldestPlayback();
  const afterStale = simulation.director.readDebugState();
  return {
    simulation,
    inFlight,
    beforeStale,
    afterStale,
    decisionsBeforeStale,
    decisionsAfterStale: simulation.observedDecisions.length,
  };
}

function optionalAssetFailureScenario(): Simulation {
  const unavailable = new Set<MotionId>(["nod"]);
  const quiet = behaviorDefinition("quietPresence");
  const acknowledge = behaviorDefinition("acknowledge");
  const simulation = new Simulation({
    seed: 53n,
    unavailableMotions: unavailable,
    definitions: [
      quiet,
      Object.freeze({
        ...acknowledge,
        motions: Object.freeze(["nod", "v2_acknowledging"]),
      }),
    ],
  });
  simulation.dispatch("turnCompleted", "critical", { completion: "standard" });
  simulation.advance(5_000);
  for (let index = 0; index < 8; index += 1) {
    simulation.dispatch("turnCompleted", "normal", { completion: "standard" });
    simulation.advance(20_000);
  }
  return simulation;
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

function isReducedMotionSafe(id: MotionId): boolean {
  return motionDefinition(id).reducedMotionSafe;
}

function behaviorDefinition(id: BehaviorId): BehaviorDefinition {
  const definition = BEHAVIOR_DEFINITIONS.find((candidate) => candidate.id === id);
  if (definition === undefined) {
    throw new Error(`Missing behavior definition for ${id}`);
  }
  return definition;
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
