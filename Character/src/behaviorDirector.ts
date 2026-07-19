import type { PhysiologyFrame } from "./ambientScheduler";
import {
  AttentionController,
  type AttentionTarget,
  type ResolvedAttention,
} from "./attentionController";
import {
  BEHAVIOR_DEFINITIONS,
  type BehaviorCauseKind,
  type BehaviorDefinition,
  type BehaviorExpression,
  type BehaviorId,
} from "./behaviorDefinitions";
import type {
  DecisionRejectionReason,
  DecisionTrace,
  DecisionTraceEntry,
} from "./decisionTrace";
import {
  advanceLifeState,
  applyLifeEffect,
  applyOutcomeImpulse,
  initialLifeState,
  type LifeState,
} from "./lifeState";
import {
  DEFAULT_IDLE_MOTION_ID,
  MOTIONS,
  motionDefinition,
  type MotionId,
} from "./motionManifest";
import type {
  CharacterEvent,
  CharacterSnapshot,
  EventImportance,
  NormalizedPointer,
} from "./protocol";
import type { BehaviorRandom } from "./seededRandom";

export interface BehaviorClock {
  nowMilliseconds(): number;
}

export interface BehaviorDirectorOptions {
  clock: BehaviorClock;
  random: BehaviorRandom;
  definitions?: readonly BehaviorDefinition[];
  isMotionAvailable(id: MotionId): boolean;
  trace?: DecisionTrace;
}

export interface BehaviorPresentation {
  motion: MotionId;
  expression: BehaviorExpression;
  expressionWeight: number;
  attention: ResolvedAttention;
  speaking: boolean;
}

export interface BehaviorSink {
  applyPresentation(presentation: BehaviorPresentation): void;
  applyPhysiology(frame: PhysiologyFrame, attention: ResolvedAttention): void;
  playFullBody(
    request: { motion: MotionId; generation: number },
    completion: (result: "finished" | "unavailable") => void,
  ): void;
  cancelFullBody(generation: number): void;
}

interface BehaviorCause {
  kind: BehaviorCauseKind;
  candidateIds: readonly BehaviorId[];
  preferredIds: readonly BehaviorId[];
  strength: number;
  receivedAt: number;
  event: CharacterEvent | null;
  semanticKey: string;
  critical: boolean;
  ambient: boolean;
  persistentDance: boolean;
  explicitDance: "arms" | "snake" | null;
  lowEnergy: boolean;
  workingGestureOpportunity: boolean;
}

interface ScoredCandidate {
  definition: BehaviorDefinition;
  score: number;
}

interface Decision {
  definition: BehaviorDefinition;
  motion: MotionId | null;
  eligible: readonly { id: BehaviorId; score: number }[];
  rejected: readonly { id: BehaviorId; reason: DecisionRejectionReason }[];
}

interface ActiveAct extends Decision {
  cause: BehaviorCause;
  generation: number;
  phase: "notice" | "perform" | "settle";
  deadline: number;
  fallbackAttempted: boolean;
  excludedMotions: Set<MotionId>;
  stateBefore: LifeState;
}

const QUIET_ID: BehaviorId = "quietPresence";
const TOP_SCORE_BAND = 0.15;
const MAXIMUM_CHOICE_COUNT = 3;
const MINIMUM_AMBIENT_MILLISECONDS = 7_000;
const AMBIENT_RANGE_MILLISECONDS = 8_000;
const MOTION_DEBT_DECAY_PER_SECOND = 0.04;
const MAXIMUM_SUSPENSION_MILLISECONDS = 60_000;
const HIGH_MOTION_DEBT = 0.75;
const DRIVE_RESTLESSNESS = 0.55;
const DRIVE_LOW_ENERGY = 0.3;
const WORKING_GESTURE_OPPORTUNITY_RATE = 0.05;
const DANCE_MOTIONS = Object.freeze(
  MOTIONS.filter(({ role, availability, premise }) =>
    role === "dance" && availability === "enabled" && premise === "none")
    .map(({ id }) => id),
);

export class BehaviorDirector {
  private readonly definitions: readonly BehaviorDefinition[];
  private readonly definitionById: ReadonlyMap<BehaviorId, BehaviorDefinition>;
  private readonly allowedFamilies: ReadonlySet<string>;
  private readonly familyLastUsed = new Map<string, number>();
  private snapshot: CharacterSnapshot | null = null;
  private highestSequence: bigint | null = null;
  private active: ActiveAct | null = null;
  private pending: BehaviorCause | null = null;
  private state: LifeState | null = null;
  private debt = 0;
  private generation = 0;
  private currentIdle: MotionId = DEFAULT_IDLE_MOTION_ID;
  private semanticAttention: Exclude<AttentionTarget, "pointer"> = "ambient";
  private currentIntensity = motionDefinition(DEFAULT_IDLE_MOTION_ID).intensity;
  private currentTransition = motionDefinition(DEFAULT_IDLE_MOTION_ID).transitionClass;
  private nextAmbientOpportunity = Number.POSITIVE_INFINITY;
  private lastNow = Number.NEGATIVE_INFINITY;
  private suspendedAt: number | null = null;
  private suspended = false;
  private temperamentSeed: bigint | null = null;
  private lastDanceMotion: MotionId | null = null;
  private danceCursor = 0;
  private disposed = false;

  public constructor(
    private readonly sink: BehaviorSink,
    private readonly attention: AttentionController,
    private readonly options: BehaviorDirectorOptions,
    private readonly onReactionCompleted?: (sequence: bigint) => void,
  ) {
    this.definitions = Object.freeze([...(this.options.definitions ?? BEHAVIOR_DEFINITIONS)]);
    this.definitionById = new Map(this.definitions.map((definition) => [
      definition.id,
      definition,
    ]));
    this.allowedFamilies = new Set(this.definitions.flatMap((definition) => [
      definition.family,
      ...definition.motions.map((motion) => motionDefinition(motion).cooldownFamily),
    ]));
  }

  public get hasActiveBehavior(): boolean {
    return this.active !== null;
  }

  public get hasActiveReaction(): boolean {
    return this.hasActiveBehavior;
  }

  public get lifeState(): LifeState {
    return this.state === null
      ? { energy: 0, restlessness: 0, engagement: 0, valence: 0 }
      : { ...this.state };
  }

  public get motionDebt(): number {
    return this.debt;
  }

  public suspend(nowMilliseconds: number): void {
    if (this.disposed || this.suspended) {
      return;
    }
    const now = this.lifecycleTime(nowMilliseconds);
    this.suspended = true;
    this.suspendedAt = now;
    this.pending = null;
    this.attention.reset(now);
    this.interruptActive(false);
  }

  public resume(nowMilliseconds: number): void {
    if (this.disposed || !this.suspended) {
      return;
    }
    const now = this.lifecycleTime(nowMilliseconds);
    const startedAt = this.suspendedAt ?? now;
    const elapsedMilliseconds = Math.min(
      Math.max(0, now - startedAt),
      MAXIMUM_SUSPENSION_MILLISECONDS,
    );
    const elapsedSeconds = elapsedMilliseconds / 1_000;
    this.suspended = false;
    this.suspendedAt = null;
    this.pending = null;
    if (this.state !== null && this.snapshot !== null) {
      this.state = advanceLifeState(this.state, {
        elapsedSeconds,
        snapshot: this.snapshot,
        quiet: false,
      });
      this.debt = clamp01(
        this.debt - elapsedSeconds * MOTION_DEBT_DECAY_PER_SECOND,
      );
    }
    this.attention.reset(now);
    this.scheduleAmbient(now);
    if (
      this.active === null &&
      this.snapshot !== null &&
      this.snapshot.renderPolicy !== "suspended"
    ) {
      this.applyContextualQuiet();
    }
  }

  public readDebugState(): Readonly<{
    lifeState: LifeState;
    motionDebt: number;
    activeBehavior: BehaviorId | null;
    lastDecision: DecisionTraceEntry | null;
  }> {
    const lifeState = Object.freeze(this.lifeState);
    const lastDecision = this.options.trace?.entries().at(-1) ?? null;
    return Object.freeze({
      lifeState,
      motionDebt: this.debt,
      activeBehavior: this.active?.definition.id ?? null,
      lastDecision,
    });
  }

  public setSnapshot(snapshot: CharacterSnapshot): boolean {
    if (
      this.disposed ||
      (this.snapshot !== null && snapshot.revision <= this.snapshot.revision)
    ) {
      return false;
    }
    this.applySnapshot(snapshot, false);
    return true;
  }

  public replaySnapshot(snapshot: CharacterSnapshot): boolean {
    if (
      this.disposed ||
      this.snapshot === null ||
      snapshot.revision !== this.snapshot.revision
    ) {
      return false;
    }
    this.applySnapshot(snapshot, true);
    return true;
  }

  public dispatchEvent(event: CharacterEvent): boolean {
    if (
      this.disposed ||
      (this.highestSequence !== null && event.sequence <= this.highestSequence)
    ) {
      return false;
    }
    this.highestSequence = event.sequence;
    if (
      this.state !== null &&
      !this.suspended &&
      this.snapshot?.renderPolicy !== "suspended"
    ) {
      const outcome = lifeOutcomeForEvent(event);
      if (outcome !== null) {
        this.state = applyOutcomeImpulse(this.state, outcome);
      }
    }
    const cause = causeForEvent(event, this.now());

    if (this.isEquivalent(cause) || this.snapshotExpresses(cause)) {
      return true;
    }
    this.submitCause(cause);
    return true;
  }

  public setPointer(
    pointer: NormalizedPointer | null,
    directInteraction = false,
  ): void {
    if (this.disposed || this.suspended || this.snapshot === null) {
      return;
    }
    const now = this.now();
    this.attention.observePointer(pointer, now, directInteraction);
    if (pointer === null || this.active !== null || this.snapshot.reducedMotion) {
      return;
    }
    const resolved = this.attention.resolve({
      nowMilliseconds: now,
      semanticTarget: "neutral",
      panelSide: this.snapshot.panelSide,
      reducedMotion: this.snapshot.reducedMotion,
      stableDuringPerform: false,
    });
    if (resolved.target === "pointer") {
      this.submitCause(interactionCause(now));
    }
  }

  public tick(delta: number, physiology: PhysiologyFrame): void {
    if (
      this.disposed ||
      this.suspended ||
      this.snapshot === null ||
      this.snapshot.renderPolicy === "suspended" ||
      this.state === null
    ) {
      return;
    }
    const now = this.now();
    const elapsedSeconds = finiteDelta(delta);
    const quiet = this.active === null;
    this.state = advanceLifeState(this.state, {
      elapsedSeconds,
      snapshot: this.snapshot,
      quiet,
    });
    if (quiet) {
      this.debt = clamp01(this.debt - elapsedSeconds * MOTION_DEBT_DECAY_PER_SECOND);
    }

    if (this.active?.phase === "notice" && now >= this.active.deadline) {
      if (
        this.pending !== null &&
        this.active.definition.interruption === "afterNotice" &&
        this.pending.strength > this.active.cause.strength
      ) {
        const pending = this.takePending();
        this.interruptActive(false);
        if (pending !== null) {
          this.startCause(pending);
        }
      } else {
        this.beginPerform(this.active.generation);
      }
    } else if (this.active?.phase === "settle" && now >= this.active.deadline) {
      this.releaseAct(this.active.generation);
    }

    if (now >= this.nextAmbientOpportunity) {
      this.scheduleAmbient(now);
      if (this.active === null && this.pending === null) {
        this.startCause(this.ambientCause(now));
      }
    }

    const attention = this.resolveAttention(
      this.semanticAttention,
      this.active?.phase === "perform",
    );
    this.sink.applyPhysiology(physiology, attention);
  }

  public dispose(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.pending = null;
    this.attention.reset(this.now());
    if (this.active !== null) {
      this.generation += 1;
      this.active = null;
      this.sink.cancelFullBody(this.generation);
    }
  }

  private applySnapshot(snapshot: CharacterSnapshot, replay: boolean): void {
    const previous = this.snapshot;
    const now = this.now();
    if (this.temperamentSeed !== snapshot.temperament.seed) {
      this.options.random.reseed(snapshot.temperament.seed);
      this.temperamentSeed = snapshot.temperament.seed;
      this.scheduleAmbient(now);
    } else if (!Number.isFinite(this.nextAmbientOpportunity)) {
      this.scheduleAmbient(now);
    }
    if (this.state === null) {
      this.state = initialLifeState(snapshot);
    }

    const avatarChanged = previous !== null && previous.avatar !== snapshot.avatar;
    const reducedMotionEnabled = previous?.reducedMotion === false && snapshot.reducedMotion;
    const dancingStopped = previous?.dancing === true && !snapshot.dancing;
    this.snapshot = snapshot;

    if (replay || avatarChanged) {
      this.invalidateActive(true);
      this.pending = null;
      this.attention.reset(now);
    } else if (reducedMotionEnabled && this.active !== null &&
      !isReducedMotionCompatible(this.active.motion)) {
      const act = this.active;
      this.generation += 1;
      act.generation = this.generation;
      act.motion = null;
      this.sink.cancelFullBody(this.generation);
      this.enterSettle(this.generation);
    } else if (dancingStopped && this.active?.cause.persistentDance === true) {
      this.interruptActive();
    }

    if (
      this.active === null &&
      !this.suspended &&
      snapshot.renderPolicy !== "suspended"
    ) {
      this.applyContextualQuiet();
    }

    if (snapshot.dancing && previous?.dancing !== true) {
      this.lastDanceMotion = null;
      this.danceCursor = randomIndex(this.options.random, DANCE_MOTIONS.length);
    }
    if (
      snapshot.dancing &&
      !snapshot.reducedMotion &&
      (previous?.dancing !== true || previous.reducedMotion || replay || avatarChanged)
    ) {
      if (this.active === null) {
        this.startCause(persistentDanceCause(now));
      }
      return;
    }

    if (previous !== null && !replay && this.active === null) {
      const modeCause = causeForSnapshotTransition(previous, snapshot, now);
      if (modeCause !== null) {
        this.submitCause(modeCause);
      } else if (
        snapshot.renderPolicy !== "suspended" &&
        this.pending !== null
      ) {
        const pending = this.takePending();
        if (pending !== null) {
          this.startCause(pending);
        }
      }
    }
  }

  private submitCause(cause: BehaviorCause): void {
    if (this.snapshot === null || this.disposed) {
      return;
    }
    if (this.suspended || this.snapshot.renderPolicy === "suspended") {
      return;
    }
    if (this.active === null) {
      this.startCause(cause);
      return;
    }
    if (cause.critical && !this.active.cause.critical) {
      this.interruptActive(false);
      this.startCause(cause);
      return;
    }
    if (
      this.active.definition.interruption === "immediate" &&
      cause.strength > this.active.cause.strength
    ) {
      this.interruptActive(false);
      this.startCause(cause);
      return;
    }
    this.queueCause(cause);
  }

  private queueCause(cause: BehaviorCause): void {
    if (cause.ambient || this.isEquivalent(cause)) {
      return;
    }
    if (this.pending === null || cause.strength >= this.pending.strength) {
      this.pending = cause;
    }
  }

  private startCause(cause: BehaviorCause): void {
    if (
      this.snapshot === null ||
      this.suspended ||
      this.snapshot.renderPolicy === "suspended"
    ) {
      return;
    }
    if (this.active !== null) {
      this.queueCause(cause);
      return;
    }
    const decision = this.selectDecision(cause, new Set());
    if (decision === null) {
      this.applyContextualQuiet();
      return;
    }
    this.pushTrace(cause, decision, "selected", this.lifeState);
    if (decision.definition.id === QUIET_ID) {
      this.applyContextualQuiet(decision.motion ?? undefined);
      if (cause.event !== null) {
        this.onReactionCompleted?.(cause.event.sequence);
      }
      this.pushTrace(cause, decision, "completed", this.lifeState);
      return;
    }

    const generation = ++this.generation;
    this.active = {
      ...decision,
      cause,
      generation,
      phase: "notice",
      deadline: this.now() + noticeMilliseconds(cause),
      fallbackAttempted: false,
      excludedMotions: new Set(),
      stateBefore: this.lifeState,
    };
    this.applyPresentation(
      this.currentIdle,
      decision.definition.notice.expression,
      decision.definition.notice.attention,
      false,
    );
  }

  private beginPerform(generation: number): void {
    const act = this.active;
    if (act === null || act.generation !== generation || act.phase !== "notice") {
      return;
    }
    if (act.motion === null) {
      this.enterSettle(generation);
      return;
    }
    act.phase = "perform";
    act.deadline = Number.POSITIVE_INFINITY;
    this.applyPresentation(
      this.currentIdle,
      act.definition.notice.expression,
      act.definition.notice.attention,
      true,
    );
    const motion = motionDefinition(act.motion);
    this.currentIntensity = motion.intensity;
    this.currentTransition = motion.transitionClass;
    this.sink.playFullBody(
      { motion: act.motion, generation },
      (result) => this.completePerform(generation, result),
    );
  }

  private completePerform(
    generation: number,
    result: "finished" | "unavailable",
  ): void {
    const act = this.active;
    if (act === null || act.generation !== generation || act.phase !== "perform") {
      return;
    }
    if (result === "finished") {
      this.enterSettle(generation);
      return;
    }

    this.pushTrace(act.cause, act, "unavailable", act.stateBefore);
    if (act.motion !== null) {
      act.excludedMotions.add(act.motion);
    }
    const idleProfile = motionDefinition(this.currentIdle);
    this.currentIntensity = idleProfile.intensity;
    this.currentTransition = idleProfile.transitionClass;
    if (!act.fallbackAttempted) {
      act.fallbackAttempted = true;
      const fallback = this.selectDecision(act.cause, act.excludedMotions);
      if (fallback !== null && fallback.definition.id !== QUIET_ID && fallback.motion !== null) {
        act.definition = fallback.definition;
        act.motion = fallback.motion;
        act.eligible = fallback.eligible;
        act.rejected = fallback.rejected;
        act.stateBefore = this.lifeState;
        this.pushTrace(act.cause, fallback, "selected", act.stateBefore);
        const fallbackProfile = motionDefinition(fallback.motion);
        this.currentIntensity = fallbackProfile.intensity;
        this.currentTransition = fallbackProfile.transitionClass;
        this.sink.playFullBody(
          { motion: fallback.motion, generation },
          (fallbackResult) => this.completePerform(generation, fallbackResult),
        );
        return;
      }
      if (fallback !== null) {
        act.definition = fallback.definition;
        act.motion = fallback.motion;
        act.eligible = fallback.eligible;
        act.rejected = fallback.rejected;
      }
    }
    const quiet = this.definitionById.get(QUIET_ID);
    if (quiet !== undefined) {
      act.definition = quiet;
      act.motion = null;
      act.stateBefore = this.lifeState;
    }
    this.enterSettle(generation);
  }

  private enterSettle(generation: number): void {
    const act = this.active;
    if (act === null || act.generation !== generation || act.phase === "settle") {
      return;
    }
    if (this.state !== null) {
      this.state = applyLifeEffect(this.state, act.definition.effects);
      const performedMotion = act.motion === null ? null : motionDefinition(act.motion);
      const debtContribution = performedMotion === null
        ? 0
        : Math.min(
          Math.max(
            act.definition.motionDebtCost + 0.5 * performedMotion.intensity,
            0,
          ),
          0.75,
        );
      this.debt = clamp01(this.debt + debtContribution);
      this.recordFamily(act.definition.family, this.now());
      if (performedMotion !== null) {
        this.recordFamily(performedMotion.cooldownFamily, this.now());
      }
    }
    const idle = this.chooseContextualIdle(act.definition.settle.idleFamily);
    this.currentIdle = idle;
    act.phase = "settle";
    act.deadline = this.now() + settleMilliseconds(act.motion);
    this.applyPresentation(
      idle,
      act.definition.settle.expression,
      act.definition.settle.attention,
      false,
    );
    if (act.cause.event !== null) {
      this.onReactionCompleted?.(act.cause.event.sequence);
    }
    this.pushTrace(act.cause, act, "completed", act.stateBefore);
  }

  private releaseAct(generation: number): void {
    if (this.active?.generation !== generation || this.active.phase !== "settle") {
      return;
    }
    this.active = null;
    const pending = this.takePending();
    if (pending !== null) {
      this.startCause(pending);
    } else if (
      this.snapshot?.dancing === true &&
      !this.snapshot.reducedMotion
    ) {
      this.startCause(persistentDanceCause(this.now()));
    } else {
      this.applyContextualQuiet();
    }
  }

  private interruptActive(applyQuiet = true): void {
    const act = this.active;
    if (act === null) {
      return;
    }
    this.pushTrace(act.cause, act, "interrupted", act.stateBefore);
    this.generation += 1;
    this.active = null;
    this.sink.cancelFullBody(this.generation);
    if (applyQuiet) {
      this.applyContextualQuiet();
    }
  }

  private invalidateActive(cancelPlayback: boolean): void {
    if (this.active === null) {
      return;
    }
    this.generation += 1;
    this.active = null;
    if (cancelPlayback) {
      this.sink.cancelFullBody(this.generation);
    }
  }

  private selectDecision(
    cause: BehaviorCause,
    excludedMotions: ReadonlySet<MotionId>,
  ): Decision | null {
    if (this.snapshot === null || this.state === null) {
      return null;
    }
    const rejected: Array<{ id: BehaviorId; reason: DecisionRejectionReason }> = [];
    let candidates: ScoredCandidate[] = [];
    const definitions = unique(cause.candidateIds)
      .map((id) => this.definitionById.get(id))
      .filter((definition): definition is BehaviorDefinition => definition !== undefined);

    for (const definition of definitions) {
      const reason = this.rejectionReason(definition, cause, excludedMotions, false);
      if (reason === null) {
        candidates.push({
          definition,
          score: this.score(definition, cause, excludedMotions),
        });
      } else {
        rejected.push({ id: definition.id, reason });
      }
    }

    if (cause.critical && !candidates.some(({ definition }) => definition.id !== QUIET_ID)) {
      const fallbackCandidates = definitions.filter((definition) =>
        definition.id !== QUIET_ID &&
        this.rejectionReason(definition, cause, excludedMotions, true) === null);
      candidates = fallbackCandidates.map((definition) => ({
        definition,
        score: this.score(definition, cause, excludedMotions),
      }));
    } else if (cause.critical) {
      candidates = candidates.filter(({ definition }) => definition.id !== QUIET_ID);
    }

    if (candidates.length === 0) {
      return null;
    }
    candidates.sort((left, right) =>
      right.score - left.score || definitionOrder(this.definitions, left.definition.id) -
        definitionOrder(this.definitions, right.definition.id));
    const eligible = candidates.map(({ definition, score }) => ({
      id: definition.id,
      score,
    }));
    const selected = chooseTopBand(candidates, this.options.random);
    const motion = selected.definition.id === QUIET_ID
      ? this.chooseContextualIdle(selected.definition.settle.idleFamily)
      : this.chooseMotion(selected.definition, cause, excludedMotions);

    if (motion === undefined) {
      rejected.push({ id: selected.definition.id, reason: "unavailable" });
      const quiet = candidates.find(({ definition }) => definition.id === QUIET_ID);
      if (quiet === undefined) {
        return null;
      }
      return {
        definition: quiet.definition,
        motion: this.chooseContextualIdle(quiet.definition.settle.idleFamily),
        eligible,
        rejected,
      };
    }
    return {
      definition: selected.definition,
      motion,
      eligible,
      rejected,
    };
  }

  private rejectionReason(
    definition: BehaviorDefinition,
    cause: BehaviorCause,
    excludedMotions: ReadonlySet<MotionId>,
    criticalFallback: boolean,
  ): DecisionRejectionReason | null {
    if (this.snapshot === null || this.state === null) {
      return "cause";
    }
    if (!definition.causes.includes(cause.kind)) {
      return "cause";
    }
    if (this.snapshot.renderPolicy === "suspended") {
      return "suspended";
    }
    if (
      cause.event !== null &&
      this.now() - cause.receivedAt > definition.maximumAgeMilliseconds
    ) {
      return "stale";
    }
    if (
      definition.id !== QUIET_ID &&
      !criticalFallback &&
      this.state.energy < definition.minimumEnergy &&
      !cause.persistentDance
    ) {
      return "energy";
    }
    const lastUsed = this.familyLastUsed.get(definition.family);
    if (
      definition.id !== QUIET_ID &&
      definition.cooldownMilliseconds > 0 &&
      lastUsed !== undefined &&
      this.now() - lastUsed < definition.cooldownMilliseconds &&
      !criticalFallback &&
      !cause.persistentDance
    ) {
      return "cooldown";
    }
    if (
      definition.id !== QUIET_ID &&
      this.debt >= HIGH_MOTION_DEBT &&
      !cause.critical &&
      !cause.persistentDance
    ) {
      return "motionDebt";
    }
    if (definition.id !== QUIET_ID) {
      const motions = this.compatibleMotions(definition, cause, excludedMotions);
      if (this.snapshot.reducedMotion && definition.reducedMotion.kind === "procedural") {
        return null;
      }
      if (motions.length === 0) {
        return this.snapshot.reducedMotion ? "reducedMotion" : "unavailable";
      }
    }
    return null;
  }

  private score(
    definition: BehaviorDefinition,
    cause: BehaviorCause,
    excludedMotions: ReadonlySet<MotionId>,
  ): number {
    if (this.snapshot === null || this.state === null) {
      return Number.NEGATIVE_INFINITY;
    }
    const semanticFit = this.semanticFit(definition, cause);
    const stateFit = affinityFit(definition.stateAffinity, this.state);
    const traitFit = affinityFit(definition.traitAffinity, this.snapshot.temperament);
    const lastUsed = this.familyLastUsed.get(definition.family);
    const cooldown = definition.cooldownMilliseconds;
    const age = lastUsed === undefined ? 0 : Math.max(0, this.now() - lastUsed);
    const novelty = cooldown === 0
      ? 0
      : lastUsed === undefined
        ? 0.25
        : 0.25 * clamp01(age / cooldown);
    const repetition = cooldown === 0 || lastUsed === undefined
      ? 0
      : definition.repetitionPenalty * Math.exp(-age / cooldown);
    const motionDebt = definition.motionDebtCost * this.debt * 2;
    const profile = this.candidateProfile(definition, cause, excludedMotions);
    const transitionCost = profile === null
      ? 0
      : 0.25 * Math.abs(this.currentIntensity - profile.intensity) +
        (profile.transitionClass !== this.currentTransition ? 0.25 : 0);
    return finiteScore(
      cause.strength + semanticFit + stateFit + traitFit + novelty - repetition -
        motionDebt - transitionCost,
    );
  }

  private semanticFit(definition: BehaviorDefinition, cause: BehaviorCause): number {
    if (this.snapshot === null) {
      return 0;
    }
    let fit = cause.preferredIds.includes(definition.id) ? 1 : 0;
    const working = this.snapshot.mode === "working" || this.snapshot.isStreaming;
    const autonomous = cause.kind === "mode" || cause.kind === "drive";
    if (working && autonomous && definition.id !== QUIET_ID) {
      fit -= 3;
    }
    if (
      cause.workingGestureOpportunity &&
      (definition.id === "think" || definition.id === "speakGesture")
    ) {
      fit += 3;
    }
    if (working && definition.id === QUIET_ID) {
      fit += 1;
    }
    if (this.snapshot.isStreaming && definition.id === "speakGesture") {
      fit += 1;
    }
    return fit;
  }

  private candidateProfile(
    definition: BehaviorDefinition,
    cause: BehaviorCause,
    excludedMotions: ReadonlySet<MotionId>,
  ): { intensity: number; transitionClass: "neutral" | "expansive" } | null {
    const motions = this.compatibleMotions(definition, cause, excludedMotions);
    if (motions.length === 0) {
      return null;
    }
    const target = this.state === null || this.snapshot === null
      ? 0
      : this.state.energy * this.snapshot.temperament.expressiveness;
    const closest = [...motions].sort((left, right) =>
      Math.abs(motionDefinition(left).intensity - target) -
      Math.abs(motionDefinition(right).intensity - target))[0]!;
    const motion = motionDefinition(closest);
    return { intensity: motion.intensity, transitionClass: motion.transitionClass };
  }

  private chooseMotion(
    definition: BehaviorDefinition,
    cause: BehaviorCause,
    excludedMotions: ReadonlySet<MotionId>,
  ): MotionId | null | undefined {
    if (this.snapshot === null || this.state === null) {
      return undefined;
    }
    if (this.snapshot.reducedMotion && definition.reducedMotion.kind === "procedural") {
      return null;
    }
    const compatible = this.compatibleMotions(definition, cause, excludedMotions);
    if (compatible.length === 0) {
      return undefined;
    }
    const explicitMotion = cause.explicitDance === "arms"
      ? "arms_dance"
      : cause.explicitDance === "snake"
        ? "snake_dance"
        : null;
    if (explicitMotion !== null && compatible.includes(explicitMotion)) {
      return explicitMotion;
    }
    if (cause.persistentDance) {
      for (let offset = 0; offset < DANCE_MOTIONS.length; offset += 1) {
        const index = (this.danceCursor + offset) % DANCE_MOTIONS.length;
        const motion = DANCE_MOTIONS[index]!;
        if (compatible.includes(motion) && motion !== this.lastDanceMotion) {
          this.danceCursor = (index + 1) % DANCE_MOTIONS.length;
          this.lastDanceMotion = motion;
          return motion;
        }
      }
    }
    const target = this.state.energy * this.snapshot.temperament.expressiveness;
    const scored = compatible.map((motion) => {
      const manifest = motionDefinition(motion);
      const familyAge = this.familyLastUsed.has(manifest.cooldownFamily)
        ? Math.max(0, this.now() - this.familyLastUsed.get(manifest.cooldownFamily)!)
        : Number.POSITIVE_INFINITY;
      const recency = Number.isFinite(familyAge)
        ? 0.15 * clamp01(familyAge / Math.max(definition.cooldownMilliseconds, 1))
        : 0.15;
      return { motion, score: 1 - Math.abs(manifest.intensity - target) + recency };
    });
    scored.sort((left, right) => right.score - left.score || left.motion.localeCompare(right.motion));
    return chooseTopBand(scored, this.options.random).motion;
  }

  private compatibleMotions(
    definition: BehaviorDefinition,
    cause: BehaviorCause,
    excludedMotions: ReadonlySet<MotionId>,
  ): readonly MotionId[] {
    if (this.snapshot === null) {
      return [];
    }
    let motions: readonly MotionId[] = definition.motions;
    if (cause.lowEnergy && definition.id === "selfAdjust") {
      motions = ["v2_yawn", "v2_relieved_sigh"];
    }
    if (cause.persistentDance) {
      motions = DANCE_MOTIONS;
    }
    if (this.snapshot.reducedMotion && definition.reducedMotion.kind === "substitute") {
      motions = definition.reducedMotion.motion === undefined
        ? []
        : [definition.reducedMotion.motion];
    }
    return unique(motions).filter((id) => {
      if (excludedMotions.has(id) || !this.options.isMotionAvailable(id)) {
        return false;
      }
      const motion = motionDefinition(id);
      if (motion.availability === "quarantined" || motion.premise !== "none") {
        return false;
      }
      if (motion.availability === "explicitOnly" && cause.kind !== "explicit") {
        return false;
      }
      if (this.snapshot!.reducedMotion && !motion.reducedMotionSafe) {
        return false;
      }
      return definition.id === QUIET_ID
        ? motion.role === "idle" && motion.loop === "repeat"
        : motion.loop === "once";
    });
  }

  private chooseContextualIdle(family: string): MotionId {
    const quiet = this.definitionById.get(QUIET_ID);
    const configured = quiet?.motions ?? [DEFAULT_IDLE_MOTION_ID];
    const candidates = configured.filter((id) => {
      const motion = motionDefinition(id);
      return motion.role === "idle" && motion.loop === "repeat" &&
        motion.family === family && motion.availability === "enabled" &&
        motion.premise === "none" && this.options.isMotionAvailable(id) &&
        (this.snapshot?.reducedMotion !== true || motion.reducedMotionSafe);
    });
    if (candidates.length === 0) {
      return DEFAULT_IDLE_MOTION_ID;
    }
    const happy = (this.state?.valence ?? 0) > 0.15;
    const scored = candidates.map((motion) => ({
      motion,
      score: (motionDefinition(motion).preload === "bootstrap" ? 0.1 : 0) +
        (happy && motion.includes("happy") ? 0.2 : 0),
    }));
    scored.sort((left, right) => right.score - left.score || left.motion.localeCompare(right.motion));
    return chooseTopBand(scored, this.options.random).motion;
  }

  private applyContextualQuiet(selectedIdle?: MotionId): void {
    if (this.snapshot === null) {
      return;
    }
    this.currentIdle = selectedIdle ?? this.chooseContextualIdle("idle");
    const context = contextualPresentation(this.snapshot);
    this.applyPresentation(
      this.currentIdle,
      context.expression,
      context.attention,
      false,
      context.expressionWeight,
    );
  }

  private applyPresentation(
    motion: MotionId,
    expression: BehaviorExpression,
    target: AttentionTarget,
    stableDuringPerform: boolean,
    expressionWeight = 1,
  ): void {
    if (this.snapshot === null) {
      return;
    }
    const semanticTarget = target === "pointer" ? "ambient" : target;
    this.semanticAttention = semanticTarget;
    const manifest = motionDefinition(motion);
    this.currentIntensity = manifest.intensity;
    this.currentTransition = manifest.transitionClass;
    this.sink.applyPresentation({
      motion,
      expression,
      expressionWeight,
      attention: this.resolveAttention(semanticTarget, stableDuringPerform),
      speaking: this.snapshot.isStreaming,
    });
  }

  private resolveAttention(
    target: Exclude<AttentionTarget, "pointer">,
    stableDuringPerform: boolean,
  ): ResolvedAttention {
    const snapshot = this.snapshot;
    return this.attention.resolve({
      nowMilliseconds: this.now(),
      semanticTarget: target,
      panelSide: snapshot?.panelSide ?? null,
      reducedMotion: snapshot?.reducedMotion ?? false,
      stableDuringPerform,
    });
  }

  private ambientCause(now: number): BehaviorCause {
    if (this.snapshot === null || this.state === null) {
      return quietCause(now);
    }
    const mode = causeForMode(this.snapshot, now, true);
    if (mode.candidateIds.some((id) => id !== QUIET_ID)) {
      const working = this.snapshot.mode === "working" || this.snapshot.isStreaming;
      if (!working) {
        return mode;
      }
      if (unitRandom(this.options.random.next()) >= WORKING_GESTURE_OPPORTUNITY_RATE) {
        return quietCause(now, "mode", true);
      }
      return { ...mode, workingGestureOpportunity: true };
    }
    if (this.state.restlessness >= DRIVE_RESTLESSNESS) {
      return driveCause(now, this.state.restlessness, false);
    }
    if (this.state.energy <= DRIVE_LOW_ENERGY) {
      return driveCause(now, 1 - this.state.energy, true);
    }
    return quietCause(now);
  }

  private scheduleAmbient(now: number): void {
    this.nextAmbientOpportunity = now + MINIMUM_AMBIENT_MILLISECONDS +
      unitRandom(this.options.random.next()) * AMBIENT_RANGE_MILLISECONDS;
  }

  private recordFamily(family: string, now: number): void {
    if (this.allowedFamilies.has(family)) {
      this.familyLastUsed.set(family, now);
    }
  }

  private takePending(): BehaviorCause | null {
    const pending = this.pending;
    this.pending = null;
    return pending;
  }

  private isEquivalent(cause: BehaviorCause): boolean {
    if (cause.event?.kind !== "requestArrived") {
      return false;
    }
    return this.active?.cause.semanticKey === cause.semanticKey ||
      this.pending?.semanticKey === cause.semanticKey;
  }

  private snapshotExpresses(cause: BehaviorCause): boolean {
    return cause.event?.kind === "requestArrived" &&
      (this.snapshot?.mode === "needsApproval" ||
        this.snapshot?.mode === "needsInput" ||
        this.snapshot?.mode === "needsAttention");
  }

  private pushTrace(
    cause: BehaviorCause,
    decision: Pick<Decision, "definition" | "motion" | "eligible" | "rejected">,
    outcome: "selected" | "completed" | "interrupted" | "unavailable",
    stateBefore: LifeState,
  ): void {
    if (this.options.trace === undefined || this.snapshot === null) {
      return;
    }
    this.options.trace.push({
      at: this.now(),
      cause: cause.kind,
      mode: this.snapshot.mode,
      stateBefore,
      eligible: decision.eligible,
      rejected: decision.rejected,
      selected: decision.definition.id,
      motion: decision.motion,
      motionDebt: this.debt,
      outcome,
    });
  }

  private now(): number {
    const value = this.options.clock.nowMilliseconds();
    const finite = Number.isFinite(value) ? value : 0;
    this.lastNow = Math.max(
      Number.isFinite(this.lastNow) ? this.lastNow : finite,
      finite,
    );
    return this.lastNow;
  }

  private lifecycleTime(value: number): number {
    const finite = Number.isFinite(value) ? value : this.now();
    this.lastNow = Math.max(
      Number.isFinite(this.lastNow) ? this.lastNow : finite,
      finite,
    );
    return this.lastNow;
  }
}

function causeForEvent(event: CharacterEvent, now: number): BehaviorCause {
  const strength = eventStrength(event.importance);
  const base = {
    strength,
    receivedAt: now,
    event,
    critical: event.importance === "critical",
    ambient: event.importance === "ambient",
    persistentDance: false,
    lowEnergy: false,
    workingGestureOpportunity: false,
  };
  switch (event.kind) {
    case "requestArrived":
      return {
        ...base,
        kind: "event",
        candidateIds: ["requestAttention", "acknowledge", QUIET_ID],
        preferredIds: ["requestAttention", "acknowledge"],
        semanticKey: "request",
        explicitDance: null,
      };
    case "turnCompleted": {
      const celebration = event.completion === "celebrationArms" ||
        event.completion === "celebrationSnake";
      return {
        ...base,
        kind: "event",
        candidateIds: celebration
          ? ["acknowledge", "celebrate", QUIET_ID]
          : ["acknowledge", QUIET_ID],
        preferredIds: celebration
          ? ["acknowledge", "celebrate"]
          : ["acknowledge"],
        semanticKey: `completion:${event.completion}`,
        explicitDance: null,
      };
    }
    case "turnInterrupted":
    case "turnFailed": {
      const recoveryStrength = event.importance === "critical" ||
          event.importance === "attention"
        ? strength
        : 1.5;
      return {
        ...base,
        kind: "recovery",
        strength: recoveryStrength,
        candidateIds: ["recover", QUIET_ID],
        preferredIds: ["recover"],
        semanticKey: "recovery",
        explicitDance: null,
      };
    }
    case "explicitCelebration":
      return {
        ...base,
        kind: "explicit",
        strength: Math.max(2.5, strength),
        candidateIds: ["celebrate", "play", QUIET_ID],
        preferredIds: ["celebrate", "play"],
        semanticKey: `celebration:${event.dance}`,
        explicitDance: event.dance,
      };
  }
}

function lifeOutcomeForEvent(
  event: CharacterEvent,
): "success" | "failure" | "interruption" | null {
  switch (event.kind) {
    case "turnCompleted":
      return "success";
    case "turnFailed":
      return "failure";
    case "turnInterrupted":
      return "interruption";
    case "requestArrived":
    case "explicitCelebration":
      return null;
  }
}

function causeForSnapshotTransition(
  previous: CharacterSnapshot,
  current: CharacterSnapshot,
  now: number,
): BehaviorCause | null {
  if (
    previous.mode === current.mode &&
    previous.isStreaming === current.isStreaming
  ) {
    return null;
  }
  if (
    (previous.mode === "offline" || previous.mode === "connecting") &&
    current.mode === "ready"
  ) {
    return makeCause("mode", ["greet", "acknowledge", QUIET_ID], ["greet", "acknowledge"], 1.5, now, "ready");
  }
  return causeForMode(current, now, false);
}

function causeForMode(
  snapshot: CharacterSnapshot,
  now: number,
  ambient: boolean,
): BehaviorCause {
  if (snapshot.mode === "working" || snapshot.isStreaming) {
    const ids: BehaviorId[] = ["think"];
    if (snapshot.isStreaming) {
      ids.push("speakGesture");
    }
    ids.push(QUIET_ID);
    return makeCause("mode", ids, ids.filter((id) => id !== QUIET_ID), 1.5, now, "working", ambient);
  }
  if (
    snapshot.mode === "needsApproval" ||
    snapshot.mode === "needsInput" ||
    snapshot.mode === "needsAttention"
  ) {
    return makeCause("mode", ["requestAttention", "acknowledge", QUIET_ID], ["requestAttention", "acknowledge"], 1.5, now, "request-mode", ambient);
  }
  return quietCause(now, "mode", ambient);
}

function interactionCause(now: number): BehaviorCause {
  return makeCause("interaction", ["acknowledge", QUIET_ID], ["acknowledge"], 1.5, now, "pointer");
}

function driveCause(now: number, pressure: number, lowEnergy: boolean): BehaviorCause {
  const ids: readonly BehaviorId[] = lowEnergy
    ? ["selfAdjust", QUIET_ID]
    : ["survey", "selfAdjust", QUIET_ID];
  return {
    ...makeCause("drive", ids, ids.filter((id) => id !== QUIET_ID), clamp01(pressure) * 2, now, lowEnergy ? "low-energy" : "restless", true),
    lowEnergy,
  };
}

function persistentDanceCause(now: number): BehaviorCause {
  return {
    ...makeCause("explicit", ["celebrate", "play", QUIET_ID], ["celebrate", "play"], 2.5, now, "persistent-dance"),
    persistentDance: true,
  };
}

function quietCause(
  now: number,
  kind: BehaviorCauseKind = "drive",
  ambient = true,
): BehaviorCause {
  return makeCause(kind, [QUIET_ID], [QUIET_ID], 0, now, "quiet", ambient);
}

function makeCause(
  kind: BehaviorCauseKind,
  candidateIds: readonly BehaviorId[],
  preferredIds: readonly BehaviorId[],
  strength: number,
  receivedAt: number,
  semanticKey: string,
  ambient = false,
): BehaviorCause {
  return {
    kind,
    candidateIds,
    preferredIds,
    strength,
    receivedAt,
    event: null,
    semanticKey,
    critical: false,
    ambient,
    persistentDance: false,
    explicitDance: null,
    lowEnergy: false,
    workingGestureOpportunity: false,
  };
}

function eventStrength(importance: EventImportance): number {
  switch (importance) {
    case "critical": return 4;
    case "attention": return 3;
    case "normal": return 2.5;
    case "ambient": return 1.5;
  }
}

function noticeMilliseconds(cause: BehaviorCause): number {
  if (cause.critical) return 120;
  if (cause.strength >= 3) return 180;
  if (cause.event !== null || cause.kind === "explicit") return 250;
  if (cause.kind === "drive") return 350;
  return 300;
}

function settleMilliseconds(motion: MotionId | null): number {
  const intensity = motion === null ? 0 : motionDefinition(motion).intensity;
  return 500 + intensity * 2_500;
}

function contextualPresentation(snapshot: CharacterSnapshot): {
  expression: BehaviorExpression;
  expressionWeight: number;
  attention: Exclude<AttentionTarget, "pointer">;
} {
  switch (snapshot.mode) {
    case "offline":
      return { expression: "subdued", expressionWeight: 1, attention: "ambient" };
    case "connecting":
      return { expression: "searching", expressionWeight: 1, attention: "ambient" };
    case "working":
      return { expression: "focused", expressionWeight: 1, attention: "work" };
    case "needsApproval":
    case "needsAttention":
      return { expression: "surprised", expressionWeight: 1, attention: "panel" };
    case "needsInput":
      return { expression: "surprised", expressionWeight: 1, attention: "user" };
    case "error":
      return { expression: "sad", expressionWeight: 0.35, attention: "ambient" };
    default:
      return { expression: "neutral", expressionWeight: 1, attention: "ambient" };
  }
}

function affinityFit<T extends object>(
  affinity: Partial<Record<keyof T, number>>,
  values: T,
): number {
  const entries = Object.entries(affinity) as Array<[keyof T, number]>;
  if (entries.length === 0) {
    return 0;
  }
  return entries.reduce((total, [key, weight]) => {
    const value = values[key];
    return total + weight * (typeof value === "number" && Number.isFinite(value) ? value : 0);
  }, 0) / entries.length;
}

function chooseTopBand<T extends { score: number }>(
  candidates: readonly T[],
  random: BehaviorRandom,
): T {
  const top = candidates[0]!;
  const band = candidates
    .filter(({ score }) => top.score - score <= TOP_SCORE_BAND)
    .slice(0, MAXIMUM_CHOICE_COUNT);
  return band[randomIndex(random, band.length)]!;
}

function randomIndex(random: BehaviorRandom, length: number): number {
  if (length <= 1) {
    return 0;
  }
  return Math.min(Math.floor(unitRandom(random.next()) * length), length - 1);
}

function unitRandom(value: number): number {
  return Number.isFinite(value) ? Math.min(Math.max(value, 0), 1 - Number.EPSILON) : 0;
}

function finiteDelta(value: number): number {
  return Number.isFinite(value) ? Math.min(Math.max(value, 0), 60) : 0;
}

function finiteScore(value: number): number {
  return Number.isFinite(value) ? value : -Number.MAX_VALUE;
}

function clamp01(value: number): number {
  return Number.isFinite(value) ? Math.min(Math.max(value, 0), 1) : 0;
}

function unique<T>(values: readonly T[]): T[] {
  return [...new Set(values)];
}

function definitionOrder(
  definitions: readonly BehaviorDefinition[],
  id: BehaviorId,
): number {
  const index = definitions.findIndex((definition) => definition.id === id);
  return index < 0 ? Number.MAX_SAFE_INTEGER : index;
}

function isReducedMotionCompatible(motion: MotionId | null): boolean {
  return motion === null || motionDefinition(motion).reducedMotionSafe;
}
