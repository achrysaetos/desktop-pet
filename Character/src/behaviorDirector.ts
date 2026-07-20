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

const DEFAULT_CLOCK: BehaviorClock = {
  nowMilliseconds: () => performance.now(),
};

export class BehaviorDirector {
  private snapshot: CharacterSnapshot | null = null;
  private highestSequence: bigint | null = null;
  private active: ActiveReaction | null = null;
  private pending: QueuedReaction | null = null;
  private generation = 0;
  private pointerTarget: NormalizedTarget | null = null;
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
  ) {}

  public get hasActiveReaction(): boolean {
    return this.active !== null;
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
      snapshot.reducedMotion !== this.snapshot.reducedMotion ||
      snapshot.renderPolicy === "suspended"
    ) {
      this.dropActiveReaction();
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
    this.prepareSnapshot(snapshot);

    this.applySnapshot(snapshot, false);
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
    if (!this.disposed) {
      this.pointerTarget = pointer === null
        ? null
        : { x: pointer.x, y: pointer.y };
    }
  }

  public tick(_delta: number, ambient: AmbientFrame): void {
    if (this.disposed) {
      return;
    }

    this.advanceActiveReaction();

    const reducedMotion = this.snapshot?.reducedMotion ?? false;
    let attention: ResolvedAttention = this.snapshot === null
      ? cloneAttention(NEUTRAL_ATTENTION)
      : persistentBehavior(this.snapshot).attention;
    if (this.active !== null) {
      attention = cloneAttention(this.active.attention);
    } else if (
      attention.category === "neutral" &&
      !reducedMotion &&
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

  public dispose(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.pending = null;
    if (this.active !== null) {
      this.dropActiveReaction();
    }
  }

  private applySnapshot(
    snapshot: CharacterSnapshot,
    forcePersistent: boolean,
  ): void {
    const previous = this.snapshot;
    const persistent = persistentBehavior(snapshot);
    const behaviorChanged = forcePersistent || previous === null ||
      !samePersistentBehavior(persistentBehavior(previous), persistent);
    if (forcePersistent) {
      this.dropActiveReaction(false);
    }
    this.snapshot = snapshot;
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
    this.snapshot = null;
    this.highestSequence = null;
    this.pointerTarget = null;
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

  private startReaction(queued: QueuedReaction): boolean {
    const snapshot = this.snapshot;
    if (snapshot === null || !this.reactionIsEligible(queued)) {
      return false;
    }
    const now = this.clock.nowMilliseconds();

    const generation = ++this.generation;
    const reaction = reactionForEvent(queued.event);
    const attention = attentionForEvent(queued.event, snapshot);
    this.active = {
      ...queued,
      generation,
      phase: "notice",
      reaction,
      attention,
      noticeUntil: now + this.tuning.noticeMilliseconds,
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
    switch (phase) {
      case "started":
        if (active.phase !== "requesting") {
          return;
        }
        active.phase = "perform";
        active.protectedUntil = active.event.kind === "requestArrived"
          ? this.clock.nowMilliseconds() + this.tuning.requestProtectedMilliseconds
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
    const active = this.active;
    if (active === null || active.generation !== generation) {
      return;
    }
    const completedSequence = active.event.sequence;
    this.active = null;
    this.onReactionCompleted?.(completedSequence);
    this.reportPersistentAttention();
    this.startPendingIfIdle();
  }

  private startPendingIfIdle(): void {
    if (this.active !== null || this.pending === null) {
      return;
    }
    const pending = this.pending;
    this.pending = null;
    if (!this.startReaction(pending)) {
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

  private reportPersistentAttention(): void {
    if (this.snapshot !== null) {
      this.reportAttentionCategory(
        persistentBehavior(this.snapshot).attention.category,
      );
    }
  }

  private reactionIsEligible(queued: QueuedReaction): boolean {
    return this.snapshot !== null &&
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
