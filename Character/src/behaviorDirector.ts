import type { AmbientFrame } from "./ambientScheduler";
import type {
  AttentionCategory,
  ResolvedAttention,
  SemanticAttentionCategory,
} from "./attention";
import type {
  CharacterEvent,
  CharacterSnapshot,
  NormalizedPointer,
  NormalizedTarget,
} from "./protocol";
import {
  BehaviorTuning,
  type DirectorTuning,
} from "./behaviorTuning";

export type BehaviorMotion =
  | "breathing_idle"
  | "acknowledging"
  | "fist_pump"
  | "hand_raising"
  | "thinking"
  | "thoughtful_head_shake"
  | "weight_shift";
export type BehaviorExpression =
  | "subdued"
  | "searching"
  | "neutral"
  | "focused"
  | "surprised"
  | "sad";
export interface PersistentBehavior {
  motion: "breathing_idle";
  expression: BehaviorExpression;
  expressionWeight: number;
  attention: ResolvedAttention<SemanticAttentionCategory>;
  placeholder: boolean;
  speaking: boolean;
}

export interface BehaviorReaction {
  motion: Exclude<BehaviorMotion, "breathing_idle">;
  restrained: boolean;
}

export type ReactionLifecyclePhase = "started" | "finished" | "cancelled";

export interface BehaviorClock {
  nowMilliseconds(): number;
}

export interface ProceduralBehavior extends AmbientFrame {
  attention: ResolvedAttention;
  expression: BehaviorExpression | null;
  expressionWeight: number;
}

export interface BehaviorSink {
  applyPersistent(behavior: PersistentBehavior): void;
  applyProcedural(behavior: ProceduralBehavior): void;
  playReaction(
    reaction: BehaviorReaction,
    generation: number,
    lifecycle: (phase: ReactionLifecyclePhase) => void,
  ): void;
  cancelReaction(generation: number): void;
}

interface QueuedReaction {
  event: CharacterEvent;
  expiresAtMilliseconds: number;
}

interface ActiveReaction extends QueuedReaction {
  generation: number;
  phase: "notice" | "requesting" | "perform" | "settle";
  reaction: BehaviorReaction | null;
  attention: ResolvedAttention<SemanticAttentionCategory>;
  noticeUntil: number;
  protectedUntil: number | null;
  settleUntil: number | null;
}

interface ActiveAutonomousReaction {
  cause: "thinking" | "weightShift";
  generation: number;
  phase: "notice" | "requesting" | "perform" | "settle";
  reaction: BehaviorReaction;
  noticeUntil: number;
  settleUntil: number | null;
}

const DEFAULT_CLOCK: BehaviorClock = {
  nowMilliseconds: () => performance.now(),
};

export class BehaviorDirector {
  private snapshot: CharacterSnapshot | null = null;
  private highestSequence: bigint | null = null;
  private active: ActiveReaction | null = null;
  private autonomous: ActiveAutonomousReaction | null = null;
  private pending: QueuedReaction | null = null;
  private generation = 0;
  private pointerTarget: NormalizedTarget | null = null;
  private pointerInside = false;
  private pointerAttention: "direct" | "passive" | null = null;
  private pointerHoldUntil: number | null = null;
  private pointerExitGraceUntil: number | null = null;
  private pointerCooldownUntil = Number.NEGATIVE_INFINITY;
  private workingElapsedMilliseconds = 0;
  private workingAttempted = false;
  private restlessness = 0;
  private quietThresholdMilliseconds: number | null = null;
  private continuityLastAt: number | null = null;
  private suspended = false;
  private reportedAttentionCategory: SemanticAttentionCategory | null = null;
  private disposed = false;

  public constructor(
    private readonly sink: BehaviorSink,
    private readonly onReactionCompleted?: (sequence: bigint) => void,
    private readonly onAttentionCategoryChanged?: (
      category: SemanticAttentionCategory,
    ) => void,
    private readonly clock: BehaviorClock = DEFAULT_CLOCK,
    private readonly tuning: DirectorTuning = BehaviorTuning.director,
    private readonly random: () => number = Math.random,
  ) {}

  public get hasActiveReaction(): boolean {
    return this.active !== null || this.autonomous !== null;
  }

  public prepareSnapshot(snapshot: CharacterSnapshot): void {
    if (this.disposed || this.snapshot === null) {
      return;
    }
    if (snapshot.contextEpoch > this.snapshot.contextEpoch) {
      this.resetEpochState();
      return;
    }
    if (snapshot.contextEpoch < this.snapshot.contextEpoch) {
      return;
    }
    if (
      snapshot.avatar !== this.snapshot.avatar ||
      snapshot.reducedMotion !== this.snapshot.reducedMotion
    ) {
      this.dropActiveReaction();
      this.dropAutonomousReaction();
    }
  }

  public setSnapshot(snapshot: CharacterSnapshot): boolean {
    if (this.disposed) {
      return false;
    }
    if (this.snapshot !== null) {
      if (snapshot.contextEpoch < this.snapshot.contextEpoch) {
        return false;
      }
      if (
        snapshot.contextEpoch === this.snapshot.contextEpoch &&
        snapshot.revision <= this.snapshot.revision
      ) {
        return false;
      }
    }
    this.accrueContinuity(this.clock.nowMilliseconds());
    this.prepareSnapshot(snapshot);

    this.applySnapshot(snapshot, false);
    if (snapshot.renderPolicy === "suspended") {
      this.suspend();
    }
    return true;
  }

  public replaySnapshot(snapshot: CharacterSnapshot): boolean {
    if (
      this.disposed ||
      this.snapshot === null ||
      snapshot.contextEpoch !== this.snapshot.contextEpoch ||
      snapshot.revision !== this.snapshot.revision
    ) {
      return false;
    }
    this.applySnapshot(snapshot, true);
    return true;
  }

  public dispatchEvent(
    event: CharacterEvent,
    expiresAtMilliseconds = Number.POSITIVE_INFINITY,
  ): boolean {
    if (
      this.disposed ||
      this.snapshot === null ||
      event.contextEpoch !== this.snapshot.contextEpoch ||
      (this.highestSequence !== null && event.sequence <= this.highestSequence) ||
      !Number.isFinite(expiresAtMilliseconds) &&
        expiresAtMilliseconds !== Number.POSITIVE_INFINITY
    ) {
      return false;
    }
    this.highestSequence = event.sequence;

    const queued = {
      event,
      expiresAtMilliseconds,
    };
    if (!this.reactionIsEligible(queued)) {
      return false;
    }
    this.accrueContinuity(this.clock.nowMilliseconds());
    if (this.autonomous !== null) {
      this.dropAutonomousReaction();
    }
    if (this.active === null) {
      return this.startReaction(queued);
    }

    if (this.pending !== null && !this.reactionIsEligible(this.pending)) {
      this.pending = null;
    }
    if (this.canPreemptActiveRequest(queued)) {
      const selected = coalescedPending(this.pending, queued);
      this.pending = null;
      this.preemptActiveReaction();
      return this.startReaction(selected);
    }

    this.pending = coalescedPending(this.pending, queued);
    return true;
  }

  public setPointer(pointer: NormalizedPointer | null): void {
    if (this.disposed || this.suspended) {
      return;
    }
    const now = this.clock.nowMilliseconds();
    this.accrueContinuity(now);
    if (pointer === null) {
      this.pointerInside = false;
      if (this.pointerAttention !== null && this.pointerExitGraceUntil === null) {
        this.pointerExitGraceUntil = Math.min(
          this.pointerHoldUntil ?? Number.POSITIVE_INFINITY,
          now + BehaviorTuning.attention.pointerExitGraceMilliseconds,
        );
      }
      return;
    }

    const entry = !this.pointerInside;
    this.pointerInside = true;
    this.pointerTarget = { x: pointer.x, y: pointer.y };
    if (this.pointerAttention !== null) {
      this.pointerExitGraceUntil = null;
    }
    if (pointer.directInteraction) {
      this.acquirePointerAttention("direct", now);
    } else if (
      entry &&
      this.pointerAttention === null &&
      now >= this.pointerCooldownUntil &&
      this.active === null
    ) {
      this.acquirePointerAttention("passive", now);
    }
    this.dropIneligibleAutonomousReaction();
  }

  public tick(_delta: number, ambient: AmbientFrame): void {
    if (this.disposed || this.suspended) {
      return;
    }

    const now = this.clock.nowMilliseconds();
    this.accrueContinuity(now);
    this.advanceActiveReaction();
    this.advanceAutonomousReaction(now);
    this.advancePointerAttention(now);
    this.attemptLongWorkMotion();
    this.attemptQuietMotion();

    let attention: ResolvedAttention = this.snapshot === null
      ? cloneAttention(NEUTRAL_ATTENTION)
      : persistentBehavior(this.snapshot).attention;
    if (this.pointerAttention === "direct" && this.pointerTarget !== null) {
      attention = {
        category: "pointer",
        target: { ...this.pointerTarget },
      };
    } else if (this.active !== null) {
      attention = cloneAttention(this.active.attention);
    } else if (
      this.pointerAttention === "passive" &&
      this.pointerTarget !== null
    ) {
      attention = {
        category: "pointer",
        target: { ...this.pointerTarget },
      };
    }

    this.sink.applyProcedural({
      attention,
      blinkWeight: ambient.blinkWeight,
      expression: this.active?.event.kind === "turnFailed" ? "subdued" : null,
      expressionWeight: this.active?.event.kind === "turnFailed" ? 1 : 0,
      vowelWeight: ambient.vowelWeight,
    });
  }

  public suspend(): void {
    if (this.disposed || this.suspended) {
      return;
    }
    this.accrueContinuity(this.clock.nowMilliseconds());
    this.suspended = true;
    this.continuityLastAt = null;
    this.pending = null;
    this.dropActiveReaction();
    this.dropAutonomousReaction();
    this.clearPointerAttention();
  }

  public resume(): void {
    if (this.disposed || !this.suspended) {
      return;
    }
    this.suspended = false;
    this.continuityLastAt = this.clock.nowMilliseconds();
  }

  public dispose(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.pending = null;
    if (this.active !== null) {
      this.dropActiveReaction();
    }
    if (this.autonomous !== null) {
      this.dropAutonomousReaction();
    }
  }

  private applySnapshot(
    snapshot: CharacterSnapshot,
    forcePersistent: boolean,
  ): void {
    const now = this.clock.nowMilliseconds();
    this.accrueContinuity(now);
    const previous = this.snapshot;
    const persistent = persistentBehavior(snapshot);
    const behaviorChanged = forcePersistent || previous === null ||
      !samePersistentBehavior(persistentBehavior(previous), persistent);
    if (forcePersistent) {
      this.dropActiveReaction(false);
      this.dropAutonomousReaction();
    }
    this.snapshot = snapshot;
    this.updateWorkingInterval(previous, snapshot);
    this.dropIneligibleAutonomousReaction();
    this.continuityLastAt = this.suspended ? null : now;
    if (behaviorChanged) {
      this.sink.applyPersistent(persistent);
    }
    if (this.active === null) {
      this.reportAttentionCategory(persistent.attention.category);
    }
    this.startPendingIfIdle();
  }

  private resetEpochState(): void {
    this.dropActiveReaction();
    this.dropAutonomousReaction();
    this.snapshot = null;
    this.highestSequence = null;
    this.clearPointerAttention();
    this.resetWorkingInterval();
    this.continuityLastAt = this.suspended
      ? null
      : this.clock.nowMilliseconds();
    this.reportedAttentionCategory = null;
  }

  private dropActiveReaction(clearPending = true): void {
    if (clearPending) {
      this.pending = null;
    }
    if (this.active === null) {
      return;
    }

    this.generation += 1;
    this.active = null;
    this.sink.cancelReaction(this.generation);
  }

  private dropAutonomousReaction(): void {
    const autonomous = this.autonomous;
    if (autonomous === null) {
      return;
    }
    if (
      autonomous.cause === "weightShift" &&
      autonomous.phase === "requesting"
    ) {
      this.restlessness = 0.75;
    }
    this.generation += 1;
    this.autonomous = null;
    this.sink.cancelReaction(this.generation);
  }

  private startReaction(
    queued: QueuedReaction,
    startAtMilliseconds = this.clock.nowMilliseconds(),
    accrueBeforeStart = true,
  ): boolean {
    const snapshot = this.snapshot;
    if (snapshot === null || !this.reactionIsEligible(queued)) {
      return false;
    }
    if (accrueBeforeStart) {
      this.accrueContinuity(startAtMilliseconds);
    }

    const generation = ++this.generation;
    const reaction = reactionForEvent(queued.event);
    const attention = attentionForEvent(queued.event, snapshot);
    this.active = {
      ...queued,
      generation,
      phase: "notice",
      reaction,
      attention,
      noticeUntil: startAtMilliseconds + this.tuning.noticeMilliseconds,
      protectedUntil: null,
      settleUntil: null,
    };
    this.reportAttentionCategory(attention.category);
    return true;
  }

  private advanceActiveReaction(): void {
    const active = this.active;
    if (active === null) {
      this.startPendingIfIdle();
      return;
    }
    const now = this.clock.nowMilliseconds();
    if (
      active.event.kind === "requestArrived" &&
      active.phase === "perform" &&
      active.protectedUntil !== null &&
      now >= active.protectedUntil &&
      this.pending !== null &&
      isTerminalEvent(this.pending.event)
    ) {
      const pending = this.pending;
      if (!this.reactionIsEligible(pending)) {
        this.pending = null;
        return;
      }
      this.pending = null;
      this.preemptActiveReaction();
      this.startReaction(pending);
      return;
    }

    if (active.phase === "notice" && now >= active.noticeUntil) {
      this.requestReactionOrSettle(active);
      return;
    }
    if (
      active.phase === "settle" &&
      active.settleUntil !== null &&
      now >= active.settleUntil
    ) {
      this.finishReaction(active.generation);
    }
  }

  private requestReactionOrSettle(active: ActiveReaction): void {
    if (this.active?.generation !== active.generation) {
      return;
    }
    const now = this.clock.nowMilliseconds();
    if (
      active.expiresAtMilliseconds < now ||
      this.snapshot === null ||
      !eventCompatibleWithSnapshot(active.event, this.snapshot)
    ) {
      this.active = null;
      this.reportPersistentAttention();
      this.startPendingIfIdle();
      return;
    }
    if (active.reaction === null || this.snapshot?.reducedMotion === true) {
      this.beginSettle(active.generation);
      return;
    }

    active.phase = "requesting";
    this.sink.playReaction(active.reaction, active.generation, (phase) => {
      this.handleReactionLifecycle(active.generation, phase);
    });
  }

  private handleReactionLifecycle(
    generation: number,
    phase: ReactionLifecyclePhase,
  ): void {
    const active = this.active;
    if (this.disposed || active === null || active.generation !== generation) {
      return;
    }
    const now = this.clock.nowMilliseconds();
    this.accrueContinuity(now);
    switch (phase) {
      case "started":
        if (active.phase !== "requesting") {
          return;
        }
        active.phase = "perform";
        this.noteDeliberateMotionStarted(false);
        active.protectedUntil = active.event.kind === "requestArrived"
          ? now + this.tuning.requestProtectedMilliseconds
          : null;
        break;
      case "finished":
      case "cancelled":
        if (active.phase !== "requesting" && active.phase !== "perform") {
          return;
        }
        this.beginSettle(generation);
        break;
    }
  }

  private beginSettle(generation: number): void {
    const active = this.active;
    if (active === null || active.generation !== generation) {
      return;
    }
    active.phase = "settle";
    active.settleUntil = this.clock.nowMilliseconds() + settleMilliseconds(
      active.event,
      this.tuning,
    );

    if (
      active.event.kind === "requestArrived" &&
      this.pending !== null &&
      isTerminalEvent(this.pending.event)
    ) {
      const pending = this.pending;
      if (!this.reactionIsEligible(pending)) {
        this.pending = null;
        return;
      }
      this.pending = null;
      this.active = null;
      this.startReaction(pending);
    }
  }

  private finishReaction(generation: number): void {
    const now = this.clock.nowMilliseconds();
    this.accrueContinuity(now);
    this.finishReactionAt(generation, now);
  }

  private finishReactionAt(generation: number, finishedAt: number): void {
    const active = this.active;
    if (active === null || active.generation !== generation) {
      return;
    }
    const completedSequence = active.event.sequence;
    this.active = null;
    this.onReactionCompleted?.(completedSequence);
    this.reportPersistentAttention();
    this.startPendingIfIdle(finishedAt, false);
  }

  private startPendingIfIdle(
    startAtMilliseconds = this.clock.nowMilliseconds(),
    accrueBeforeStart = true,
  ): void {
    if (
      this.active !== null ||
      this.autonomous !== null ||
      this.pending === null
    ) {
      return;
    }
    const pending = this.pending;
    this.pending = null;
    if (!this.startReaction(pending, startAtMilliseconds, accrueBeforeStart)) {
      this.reportPersistentAttention();
    }
  }

  private canPreemptActiveRequest(incoming: QueuedReaction): boolean {
    const active = this.active;
    if (
      active === null ||
      active.event.kind !== "requestArrived" ||
      !isTerminalEvent(incoming.event)
    ) {
      return false;
    }
    if (active.phase === "notice" || active.phase === "requesting") {
      return true;
    }
    if (active.phase === "settle") {
      return true;
    }
    return active.protectedUntil !== null &&
      this.clock.nowMilliseconds() >= active.protectedUntil;
  }

  private preemptActiveReaction(): void {
    if (this.active === null) {
      return;
    }
    this.generation += 1;
    this.active = null;
    this.sink.cancelReaction(this.generation);
  }

  private acquirePointerAttention(
    kind: "direct" | "passive",
    now: number,
  ): void {
    this.pointerAttention = kind;
    this.pointerHoldUntil = now + BehaviorTuning.attention.pointerHoldMilliseconds;
    this.pointerExitGraceUntil = null;
  }

  private advancePointerAttention(now: number): void {
    const releaseAt = this.pointerReleaseAt();
    if (releaseAt !== null && now >= releaseAt) {
      this.releasePointerAttention(releaseAt);
    }
  }

  private pointerReleaseAt(): number | null {
    if (this.pointerAttention === null || this.pointerHoldUntil === null) {
      return null;
    }
    return this.pointerInside || this.pointerExitGraceUntil === null
      ? this.pointerHoldUntil
      : Math.min(this.pointerHoldUntil, this.pointerExitGraceUntil);
  }

  private releasePointerAttention(releaseAt: number): void {
    this.pointerAttention = null;
    this.pointerHoldUntil = null;
    this.pointerExitGraceUntil = null;
    this.pointerCooldownUntil = releaseAt +
      BehaviorTuning.attention.pointerCooldownMilliseconds;
    if (!this.pointerInside) {
      this.pointerTarget = null;
    }
  }

  private clearPointerAttention(): void {
    this.pointerTarget = null;
    this.pointerInside = false;
    this.pointerAttention = null;
    this.pointerHoldUntil = null;
    this.pointerExitGraceUntil = null;
    this.pointerCooldownUntil = Number.NEGATIVE_INFINITY;
  }

  private updateWorkingInterval(
    previous: CharacterSnapshot | null,
    snapshot: CharacterSnapshot,
  ): void {
    const wasWorking = previous !== null && isContinuousWork(previous);
    const isWorking = isContinuousWork(snapshot);
    if (wasWorking && !isWorking && this.autonomous?.cause === "thinking") {
      this.dropAutonomousReaction();
    }
    if (!isWorking || !wasWorking) {
      this.resetWorkingInterval();
    }
  }

  private resetWorkingInterval(): void {
    this.workingElapsedMilliseconds = 0;
    this.workingAttempted = false;
  }

  private accrueContinuity(now: number): void {
    if (this.disposed || this.suspended || !Number.isFinite(now)) {
      this.continuityLastAt = null;
      return;
    }
    const previous = this.continuityLastAt;
    this.continuityLastAt = now;
    if (previous === null || now <= previous) {
      return;
    }
    let cursor = previous;
    this.processContinuityBoundariesAt(cursor);
    while (cursor < now) {
      const boundary = this.nextContinuityBoundary(cursor, now);
      const segmentEnd = boundary ?? now;
      this.accrueContinuitySegment(segmentEnd - cursor);
      cursor = segmentEnd;
      if (boundary === null) {
        break;
      }
      this.processContinuityBoundariesAt(boundary);
    }
  }

  private nextContinuityBoundary(cursor: number, now: number): number | null {
    const candidates = [
      this.pointerReleaseAt(),
      this.active?.phase === "settle" ? this.active.settleUntil : null,
      this.autonomous?.phase === "settle"
        ? this.autonomous.settleUntil
        : null,
    ].filter((candidate): candidate is number =>
      candidate !== null && candidate > cursor && candidate <= now
    );
    return candidates.length === 0 ? null : Math.min(...candidates);
  }

  private processContinuityBoundariesAt(time: number): void {
    const pointerReleaseAt = this.pointerReleaseAt();
    if (pointerReleaseAt !== null && pointerReleaseAt <= time) {
      this.releasePointerAttention(pointerReleaseAt);
    }
    const semantic = this.active;
    if (
      semantic?.phase === "settle" &&
      semantic.settleUntil !== null &&
      semantic.settleUntil <= time
    ) {
      this.finishReactionAt(semantic.generation, semantic.settleUntil);
    }
    const autonomous = this.autonomous;
    if (
      autonomous?.phase === "settle" &&
      autonomous.settleUntil !== null &&
      autonomous.settleUntil <= time
    ) {
      this.finishAutonomousReactionAt(
        autonomous.generation,
        autonomous.settleUntil,
      );
    }
  }

  private accrueContinuitySegment(elapsed: number): void {
    if (elapsed <= 0) {
      return;
    }
    if (
      this.snapshot !== null &&
      this.snapshot.renderPolicy !== "suspended" &&
      isContinuousWork(this.snapshot)
    ) {
      const before = this.workingElapsedMilliseconds;
      this.workingElapsedMilliseconds += elapsed;
      if (
        !this.workingAttempted &&
        before < this.tuning.longWorkMilliseconds &&
        this.workingElapsedMilliseconds >= this.tuning.longWorkMilliseconds &&
        (
          this.snapshot.reducedMotion ||
          this.active !== null ||
          this.autonomous !== null
        )
      ) {
        this.workingAttempted = true;
      }
    }
    if (!this.isEligibleQuietTime()) {
      return;
    }
    const threshold = this.ensureQuietThreshold();
    const accumulated = this.restlessness + elapsed / threshold;
    this.restlessness = accumulated >= 1 - 1e-12
      ? 1
      : accumulated;
  }

  private ensureQuietThreshold(): number {
    if (this.quietThresholdMilliseconds !== null) {
      return this.quietThresholdMilliseconds;
    }
    const minimum = this.tuning.quietThresholdMinimumMilliseconds;
    const maximum = this.tuning.quietThresholdMaximumMilliseconds;
    const sample = this.random();
    const unit = Number.isFinite(sample)
      ? Math.min(1, Math.max(0, sample))
      : 0.5;
    this.quietThresholdMilliseconds = minimum + (maximum - minimum) * unit;
    return this.quietThresholdMilliseconds;
  }

  private isEligibleQuietTime(): boolean {
    return !this.suspended &&
      this.snapshot?.mode === "ready" &&
      this.snapshot.renderPolicy !== "suspended" &&
      this.snapshot.isStreaming === false &&
      this.snapshot.hasActiveTool === false &&
      this.snapshot.reducedMotion === false &&
      this.active === null &&
      this.autonomous === null &&
      this.pointerAttention === null;
  }

  private attemptLongWorkMotion(): void {
    if (
      this.workingAttempted ||
      this.snapshot === null ||
      !isContinuousWork(this.snapshot) ||
      this.workingElapsedMilliseconds < this.tuning.longWorkMilliseconds
    ) {
      return;
    }
    this.workingAttempted = true;
    if (
      this.snapshot.reducedMotion ||
      this.active !== null ||
      this.autonomous !== null
    ) {
      return;
    }
    this.startAutonomousReaction("thinking");
  }

  private attemptQuietMotion(): void {
    if (this.restlessness < 1 || !this.isEligibleQuietTime()) {
      return;
    }
    this.startAutonomousReaction("weightShift");
  }

  private startAutonomousReaction(
    cause: ActiveAutonomousReaction["cause"],
  ): void {
    if (
      this.suspended ||
      this.snapshot?.reducedMotion !== false ||
      this.active !== null ||
      this.autonomous !== null
    ) {
      return;
    }
    const now = this.clock.nowMilliseconds();
    const generation = ++this.generation;
    this.autonomous = {
      cause,
      generation,
      phase: "notice",
      reaction: {
        motion: cause === "thinking" ? "thinking" : "weight_shift",
        restrained: true,
      },
      noticeUntil: now + this.tuning.noticeMilliseconds,
      settleUntil: null,
    };
  }

  private autonomousReactionIsEligible(
    autonomous: ActiveAutonomousReaction,
  ): boolean {
    return this.autonomousNativeFactsAreEligible(autonomous) &&
      (
        autonomous.cause === "thinking" ||
        this.pointerAttention === null
      );
  }

  private autonomousNativeFactsAreEligible(
    autonomous: ActiveAutonomousReaction,
  ): boolean {
    const snapshot = this.snapshot;
    if (
      this.suspended ||
      snapshot === null ||
      snapshot.renderPolicy === "suspended" ||
      snapshot.reducedMotion ||
      this.active !== null
    ) {
      return false;
    }
    if (autonomous.cause === "thinking") {
      return isContinuousWork(snapshot);
    }
    return snapshot.mode === "ready" &&
      !snapshot.isStreaming &&
      !snapshot.hasActiveTool;
  }

  private dropIneligibleAutonomousReaction(): void {
    const autonomous = this.autonomous;
    if (autonomous === null) {
      return;
    }
    const pointerBlocksPreStartWeight = autonomous.cause === "weightShift" &&
      (autonomous.phase === "notice" || autonomous.phase === "requesting") &&
      this.pointerAttention !== null;
    if (
      !this.autonomousNativeFactsAreEligible(autonomous) ||
      pointerBlocksPreStartWeight
    ) {
      this.dropAutonomousReaction();
    }
  }

  private advanceAutonomousReaction(now: number): void {
    const autonomous = this.autonomous;
    if (autonomous === null) {
      return;
    }
    if (autonomous.phase === "notice" && now >= autonomous.noticeUntil) {
      if (!this.autonomousReactionIsEligible(autonomous)) {
        this.dropAutonomousReaction();
        return;
      }
      autonomous.phase = "requesting";
      this.sink.playReaction(
        autonomous.reaction,
        autonomous.generation,
        (phase) => {
          this.handleAutonomousLifecycle(autonomous.generation, phase);
        },
      );
      return;
    }
    if (
      autonomous.phase === "settle" &&
      autonomous.settleUntil !== null &&
      now >= autonomous.settleUntil
    ) {
      this.finishAutonomousReactionAt(
        autonomous.generation,
        autonomous.settleUntil,
      );
    }
  }

  private finishAutonomousReactionAt(
    generation: number,
    finishedAt: number,
  ): void {
    if (this.autonomous?.generation !== generation) {
      return;
    }
    this.autonomous = null;
    this.startPendingIfIdle(finishedAt, false);
  }

  private handleAutonomousLifecycle(
    generation: number,
    phase: ReactionLifecyclePhase,
  ): void {
    const autonomous = this.autonomous;
    if (
      this.disposed ||
      autonomous === null ||
      autonomous.generation !== generation
    ) {
      return;
    }
    const now = this.clock.nowMilliseconds();
    this.accrueContinuity(now);
    if (phase === "started") {
      if (autonomous.phase !== "requesting") {
        return;
      }
      autonomous.phase = "perform";
      this.noteDeliberateMotionStarted(autonomous.cause === "weightShift");
      return;
    }
    if (phase === "finished") {
      if (autonomous.phase !== "perform") {
        return;
      }
      autonomous.phase = "settle";
      autonomous.settleUntil = now + this.tuning.defaultSettleMilliseconds;
      return;
    }
    if (autonomous.phase === "requesting") {
      if (autonomous.cause === "weightShift") {
        this.restlessness = 0.75;
      }
      this.autonomous = null;
      this.continuityLastAt = now;
      this.startPendingIfIdle();
    } else if (autonomous.phase === "perform") {
      autonomous.phase = "settle";
      autonomous.settleUntil = now + this.tuning.defaultSettleMilliseconds;
    }
  }

  private noteDeliberateMotionStarted(weightShift: boolean): void {
    if (weightShift) {
      this.restlessness = 0;
      this.quietThresholdMilliseconds = null;
      this.ensureQuietThreshold();
      return;
    }
    this.restlessness = Math.max(0, this.restlessness - 0.6);
  }

  private reportPersistentAttention(): void {
    if (this.snapshot !== null) {
      this.reportAttentionCategory(
        persistentBehavior(this.snapshot).attention.category,
      );
    }
  }

  private reactionIsEligible(queued: QueuedReaction): boolean {
    return !this.suspended &&
      this.snapshot !== null &&
      queued.expiresAtMilliseconds >= this.clock.nowMilliseconds() &&
      eventCompatibleWithSnapshot(queued.event, this.snapshot);
  }

  private reportAttentionCategory(category: SemanticAttentionCategory): void {
    if (category === this.reportedAttentionCategory) {
      return;
    }
    this.reportedAttentionCategory = category;
    this.onAttentionCategoryChanged?.(category);
  }
}

function samePersistentBehavior(
  before: PersistentBehavior,
  after: PersistentBehavior,
): boolean {
  return before.motion === after.motion &&
    before.expression === after.expression &&
    before.expressionWeight === after.expressionWeight &&
    before.attention.category === after.attention.category &&
    sameTarget(before.attention.target, after.attention.target) &&
    before.placeholder === after.placeholder &&
    before.speaking === after.speaking;
}

function isContinuousWork(snapshot: CharacterSnapshot): boolean {
  return snapshot.mode === "working" && !snapshot.isStreaming;
}

function persistentBehavior(snapshot: CharacterSnapshot): PersistentBehavior {
  let expression: BehaviorExpression = "neutral";
  let attention: ResolvedAttention<SemanticAttentionCategory> =
    cloneAttention(NEUTRAL_ATTENTION);
  let expressionWeight = 1;
  let placeholder = false;

  switch (snapshot.mode) {
    case "offline":
      expression = "subdued";
      break;
    case "connecting":
      expression = "searching";
      break;
    case "needsFolder":
      attention = panelOrUserAttention(snapshot.panelTarget);
      break;
    case "working":
      expression = "focused";
      attention = cloneAttention(WORK_ATTENTION);
      placeholder = !snapshot.isStreaming;
      break;
    case "needsApproval":
    case "needsAttention":
      expression = "surprised";
      attention = panelOrUserAttention(snapshot.panelTarget);
      break;
    case "needsInput":
      expression = "surprised";
      attention = panelOrUserAttention(snapshot.panelTarget);
      break;
    case "error":
      break;
    case "ready":
    case "unknown":
      break;
  }

  return {
    motion: "breathing_idle",
    expression,
    expressionWeight,
    attention,
    placeholder,
    speaking: snapshot.isStreaming,
  };
}

function panelOrUserAttention(
  panelTarget: CharacterSnapshot["panelTarget"],
): ResolvedAttention<SemanticAttentionCategory> {
  return panelTarget === null
    ? cloneAttention(USER_ATTENTION)
    : { category: "panel", target: { ...panelTarget } };
}

function cloneAttention<Category extends AttentionCategory>(
  attention: ResolvedAttention<Category>,
): ResolvedAttention<Category> {
  return {
    category: attention.category,
    target: { ...attention.target },
  };
}

function reactionForEvent(event: CharacterEvent): BehaviorReaction | null {
  let motion: BehaviorReaction["motion"];
  switch (event.kind) {
    case "turnCompleted":
      motion = "acknowledging";
      break;
    case "turnInterrupted":
      return null;
    case "turnFailed":
      motion = "thoughtful_head_shake";
      break;
    case "requestArrived":
      motion = "hand_raising";
      break;
    case "exceptionalSuccess":
      motion = "fist_pump";
      break;
  }

  return { motion, restrained: false };
}

function sameTarget(
  before: NormalizedTarget | null,
  after: NormalizedTarget | null,
): boolean {
  return before === null
    ? after === null
    : after !== null && before.x === after.x && before.y === after.y;
}

function coalescedPending(
  pending: QueuedReaction | null,
  incoming: QueuedReaction,
): QueuedReaction {
  if (pending === null) {
    return incoming;
  }
  const pendingClass = semanticClass(pending.event);
  const incomingClass = semanticClass(incoming.event);
  if (pendingClass === incomingClass) {
    return incoming;
  }
  if (
    (pendingClass === "success" && incomingClass === "failure") ||
    (pendingClass === "failure" && incomingClass === "success")
  ) {
    return incomingClass === "failure" ? incoming : pending;
  }
  if (pendingClass === "request" || incomingClass === "request") {
    return incomingClass === "request" ? pending : incoming;
  }
  return incoming;
}

function semanticClass(
  event: CharacterEvent,
): "request" | "success" | "failure" | "interruption" {
  switch (event.kind) {
    case "requestArrived":
      return "request";
    case "turnCompleted":
    case "exceptionalSuccess":
      return "success";
    case "turnFailed":
      return "failure";
    case "turnInterrupted":
      return "interruption";
  }
}

function isTerminalEvent(event: CharacterEvent): boolean {
  return event.kind !== "requestArrived";
}

function eventCompatibleWithSnapshot(
  event: CharacterEvent,
  snapshot: CharacterSnapshot,
): boolean {
  if (
    event.contextEpoch !== snapshot.contextEpoch ||
    snapshot.renderPolicy === "suspended"
  ) {
    return false;
  }
  switch (event.kind) {
    case "requestArrived":
      return snapshot.mode === "needsApproval" ||
        snapshot.mode === "needsInput" ||
        snapshot.mode === "needsAttention";
    case "turnCompleted":
    case "turnInterrupted":
    case "exceptionalSuccess":
      return snapshot.mode === "ready" &&
        !snapshot.isStreaming &&
        !snapshot.hasActiveTool;
    case "turnFailed":
      return snapshot.mode === "error" &&
        !snapshot.isStreaming &&
        !snapshot.hasActiveTool;
  }
}

function attentionForEvent(
  event: CharacterEvent,
  snapshot: CharacterSnapshot,
): ResolvedAttention<SemanticAttentionCategory> {
  switch (event.kind) {
    case "requestArrived":
      return panelOrUserAttention(snapshot.panelTarget);
    case "turnInterrupted":
      return cloneAttention(persistentBehavior(snapshot).attention);
    case "turnCompleted":
    case "turnFailed":
    case "exceptionalSuccess":
      return cloneAttention(USER_ATTENTION);
  }
}

function settleMilliseconds(
  event: CharacterEvent,
  tuning: DirectorTuning,
): number {
  return event.kind === "turnCompleted"
    ? tuning.completionSettleMilliseconds
    : tuning.defaultSettleMilliseconds;
}

const NEUTRAL_ATTENTION: ResolvedAttention<"neutral"> = {
  category: "neutral",
  target: { x: 0.5, y: 0.5 },
};
const USER_ATTENTION: ResolvedAttention<"user"> = {
  category: "user",
  target: { x: 0.5, y: 0.35 },
};
const WORK_ATTENTION: ResolvedAttention<"work"> = {
  category: "work",
  target: { x: 0.5, y: 0.45 },
};
