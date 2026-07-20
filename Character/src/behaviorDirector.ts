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

export interface ProceduralBehavior extends AmbientFrame {
  attention: ResolvedAttention;
}

export interface BehaviorSink {
  applyPersistent(behavior: PersistentBehavior): void;
  applyProcedural(behavior: ProceduralBehavior): void;
  playReaction(
    reaction: BehaviorReaction,
    generation: number,
    completion: () => void,
  ): void;
  cancelReaction(generation: number): void;
}

interface QueuedReaction {
  event: CharacterEvent;
  priority: number;
}

interface ActiveReaction extends QueuedReaction {
  generation: number;
}

export class BehaviorDirector {
  private snapshot: CharacterSnapshot | null = null;
  private highestSequence: bigint | null = null;
  private active: ActiveReaction | null = null;
  private pending: QueuedReaction | null = null;
  private generation = 0;
  private pointerTarget: NormalizedTarget | null = null;
  private disposed = false;

  public constructor(
    private readonly sink: BehaviorSink,
    private readonly onReactionCompleted?: (sequence: bigint) => void,
    private readonly onAttentionCategoryChanged?: (
      category: SemanticAttentionCategory,
    ) => void,
  ) {}

  public get hasActiveReaction(): boolean {
    return this.active !== null;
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
      if (snapshot.contextEpoch !== this.snapshot.contextEpoch) {
        this.resetEpochState();
      }
    }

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

  public dispatchEvent(event: CharacterEvent): boolean {
    if (
      this.disposed ||
      this.snapshot === null ||
      event.contextEpoch !== this.snapshot.contextEpoch ||
      (this.highestSequence !== null && event.sequence <= this.highestSequence)
    ) {
      return false;
    }
    this.highestSequence = event.sequence;

    const queued = { event, priority: eventPriority(event) };
    if (this.active === null) {
      this.startReaction(queued);
    } else if (this.pending === null || queued.priority >= this.pending.priority) {
      this.pending = queued;
    }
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

    const reducedMotion = this.snapshot?.reducedMotion ?? false;
    let attention: ResolvedAttention = this.snapshot === null
      ? cloneAttention(NEUTRAL_ATTENTION)
      : persistentBehavior(this.snapshot).attention;
    if (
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
      vowelWeight: ambient.vowelWeight,
    });
  }

  public dispose(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.pending = null;
    this.generation += 1;
    if (this.active !== null) {
      this.sink.cancelReaction(this.generation);
      this.active = null;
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
    const invalidatesReaction = previous !== null &&
      (forcePersistent || reactionInvalidatedBy(previous, snapshot));
    if (invalidatesReaction) {
      this.cancelReactionGeneration(false);
    }
    this.snapshot = snapshot;
    if (behaviorChanged) {
      this.sink.applyPersistent(persistent);
    }
    if (
      previous === null ||
      persistentBehavior(previous).attention.category !==
        persistent.attention.category
    ) {
      this.onAttentionCategoryChanged?.(persistent.attention.category);
    }
    if (this.active === null && this.pending !== null) {
      const pending = this.pending;
      this.pending = null;
      this.startReaction(pending);
    }
  }

  private resetEpochState(): void {
    this.cancelReactionGeneration();
    this.snapshot = null;
    this.highestSequence = null;
    this.pointerTarget = null;
  }

  private cancelReactionGeneration(clearPending = true): void {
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

  private startReaction(queued: QueuedReaction): void {
    if (this.snapshot?.reducedMotion === true) {
      this.onReactionCompleted?.(queued.event.sequence);
      return;
    }
    const generation = ++this.generation;
    this.active = { ...queued, generation };
    const reaction = reactionForEvent(queued.event);
    this.sink.playReaction(reaction, generation, () => {
      if (
        this.disposed ||
        this.active === null ||
        this.active.generation !== generation
      ) {
        return;
      }
      const completedSequence = this.active.event.sequence;
      this.active = null;
      this.onReactionCompleted?.(completedSequence);
      const pending = this.pending;
      this.pending = null;
      if (pending !== null) {
        this.startReaction(pending);
      }
    });
  }
}

function reactionInvalidatedBy(
  previous: CharacterSnapshot,
  next: CharacterSnapshot,
): boolean {
  if (
    previous.avatar !== next.avatar ||
    previous.reducedMotion !== next.reducedMotion
  ) {
    return true;
  }

  return !samePersistentBehavior(
    persistentBehavior(previous),
    persistentBehavior(next),
  );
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
      expression = "sad";
      expressionWeight = 0.35;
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

function reactionForEvent(event: CharacterEvent): BehaviorReaction {
  let motion: BehaviorReaction["motion"];
  switch (event.kind) {
    case "turnCompleted":
    case "exceptionalSuccess":
      motion = "acknowledging";
      break;
    case "turnInterrupted":
    case "turnFailed":
      motion = "thoughtful_head_shake";
      break;
    case "requestArrived":
      motion = "acknowledging";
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

function eventPriority(event: CharacterEvent): number {
  switch (event.importance) {
    case "ambient":
      return 0;
    case "normal":
      return 1;
    case "attention":
      return 2;
    case "critical":
      return 3;
  }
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
