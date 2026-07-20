import type { AmbientFrame } from "./ambientScheduler";
import type {
  CharacterEvent,
  CharacterSnapshot,
  NormalizedPointer,
  NormalizedTarget,
} from "./protocol";

export type BehaviorMotion =
  | "standing_idle"
  | "talking"
  | "nod"
  | "head_shake"
  | "arms_dance"
  | "snake_dance";
export type BehaviorExpression =
  | "subdued"
  | "searching"
  | "neutral"
  | "focused"
  | "surprised"
  | "sad";
export type BehaviorGaze =
  | "ambient"
  | "panel"
  | "user"
  | "focused"
  | "searching";

export interface PersistentBehavior {
  motion: "standing_idle" | "talking";
  expression: BehaviorExpression;
  expressionWeight: number;
  gaze: BehaviorGaze;
  placeholder: boolean;
  speaking: boolean;
  panelTarget: CharacterSnapshot["panelTarget"];
}

export interface BehaviorReaction {
  motion: Exclude<BehaviorMotion, "standing_idle" | "talking">;
  restrained: boolean;
}

export interface ProceduralBehavior extends AmbientFrame {
  pointer: NormalizedTarget | null;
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

interface ActiveContinuousDance {
  dance: "arms" | "snake";
  generation: number;
}

export class BehaviorDirector {
  private snapshot: CharacterSnapshot | null = null;
  private highestSequence: bigint | null = null;
  private active: ActiveReaction | null = null;
  private activeContinuousDance: ActiveContinuousDance | null = null;
  private pending: QueuedReaction | null = null;
  private nextContinuousDance: ActiveContinuousDance["dance"] = "arms";
  private generation = 0;
  private pointerTarget: NormalizedTarget | null = null;
  private easedPointer: NormalizedTarget = { x: 0.5, y: 0.5 };
  private allowsProceduralGaze = true;
  private disposed = false;

  public constructor(
    private readonly sink: BehaviorSink,
    private readonly onReactionCompleted?: (sequence: bigint) => void,
  ) {}

  public get hasActiveReaction(): boolean {
    return this.active !== null || this.activeContinuousDance !== null;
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
      this.cancelContinuousDance();
      this.startReaction(queued);
    } else if (this.pending === null || queued.priority >= this.pending.priority) {
      this.pending = queued;
    }
    return true;
  }

  public setPointer(pointer: NormalizedPointer | null): void {
    if (!this.disposed) {
      this.pointerTarget = pointer;
    }
  }

  public tick(delta: number, ambient: AmbientFrame): void {
    if (this.disposed) {
      return;
    }

    const reducedMotion = this.snapshot?.reducedMotion ?? false;
    let pointer: NormalizedTarget | null = null;
    if (
      this.allowsProceduralGaze &&
      !reducedMotion &&
      this.pointerTarget !== null
    ) {
      const factor = pointerEasingFactor(delta);
      this.easedPointer = {
        x: this.easedPointer.x + (this.pointerTarget.x - this.easedPointer.x) * factor,
        y: this.easedPointer.y + (this.pointerTarget.y - this.easedPointer.y) * factor,
      };
      pointer = { ...this.easedPointer };
    }

    this.sink.applyProcedural({
      blinkWeight: ambient.blinkWeight,
      unattendedGaze: reducedMotion || !this.allowsProceduralGaze
        ? null
        : ambient.unattendedGaze,
      vowelWeight: ambient.vowelWeight,
      pointer,
    });
  }

  public dispose(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.pending = null;
    this.generation += 1;
    if (this.active !== null || this.activeContinuousDance !== null) {
      this.sink.cancelReaction(this.generation);
      this.active = null;
      this.activeContinuousDance = null;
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
    if (snapshot.dancing && previous?.dancing !== true) {
      this.nextContinuousDance = "arms";
    }
    this.snapshot = snapshot;
    this.allowsProceduralGaze = persistent.gaze === "ambient";
    if (behaviorChanged) {
      this.sink.applyPersistent(persistent);
    }
    if (this.active === null && this.pending !== null) {
      const pending = this.pending;
      this.pending = null;
      this.startReaction(pending);
    } else {
      this.reconcileContinuousDance();
    }
  }

  private resetEpochState(): void {
    this.cancelReactionGeneration();
    this.snapshot = null;
    this.highestSequence = null;
    this.pointerTarget = null;
    this.easedPointer = { x: 0.5, y: 0.5 };
    this.allowsProceduralGaze = true;
  }

  private cancelReactionGeneration(clearPending = true): void {
    if (clearPending) {
      this.pending = null;
    }
    if (this.active === null && this.activeContinuousDance === null) {
      return;
    }

    this.generation += 1;
    this.active = null;
    this.activeContinuousDance = null;
    this.sink.cancelReaction(this.generation);
  }

  private startReaction(queued: QueuedReaction): void {
    const generation = ++this.generation;
    this.active = { ...queued, generation };
    const reaction = reactionForEvent(
      queued.event,
      this.snapshot?.reducedMotion ?? false,
    );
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
      } else {
        this.reconcileContinuousDance();
      }
    });
  }

  private reconcileContinuousDance(): void {
    const shouldDance = this.snapshot?.dancing === true && !this.snapshot.reducedMotion;
    if (!shouldDance) {
      this.cancelContinuousDance();
      return;
    }
    if (
      this.active !== null ||
      this.activeContinuousDance !== null ||
      this.pending !== null
    ) {
      return;
    }

    const dance = this.nextContinuousDance;
    const generation = ++this.generation;
    this.activeContinuousDance = { dance, generation };
    this.sink.playReaction(
      {
        motion: dance === "arms" ? "arms_dance" : "snake_dance",
        restrained: false,
      },
      generation,
      () => {
        if (
          this.disposed ||
          this.activeContinuousDance?.generation !== generation
        ) {
          return;
        }
        this.activeContinuousDance = null;
        this.nextContinuousDance = dance === "arms" ? "snake" : "arms";
        this.reconcileContinuousDance();
      },
    );
  }

  private cancelContinuousDance(): void {
    if (this.activeContinuousDance === null) {
      return;
    }
    this.generation += 1;
    this.activeContinuousDance = null;
    this.sink.cancelReaction(this.generation);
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
    before.gaze === after.gaze &&
    before.placeholder === after.placeholder &&
    before.speaking === after.speaking &&
    (
      before.gaze !== "panel" ||
      sameTarget(before.panelTarget, after.panelTarget)
    );
}

export function pointerEasingFactor(delta: number): number {
  return 1 - Math.exp(-8 * Math.max(0, delta));
}

function persistentBehavior(snapshot: CharacterSnapshot): PersistentBehavior {
  let expression: BehaviorExpression = "neutral";
  let gaze: BehaviorGaze = "ambient";
  let expressionWeight = 1;
  let placeholder = false;

  switch (snapshot.mode) {
    case "offline":
      expression = "subdued";
      break;
    case "connecting":
      expression = "searching";
      gaze = "searching";
      break;
    case "needsFolder":
      gaze = "panel";
      break;
    case "working":
      expression = "focused";
      gaze = "focused";
      placeholder = !snapshot.isStreaming;
      break;
    case "needsApproval":
    case "needsAttention":
      expression = "surprised";
      gaze = "panel";
      break;
    case "needsInput":
      expression = "surprised";
      gaze = "user";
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
    motion: snapshot.isStreaming ? "talking" : "standing_idle",
    expression,
    expressionWeight,
    gaze,
    placeholder,
    speaking: snapshot.isStreaming,
    panelTarget: snapshot.panelTarget,
  };
}

function reactionForEvent(
  event: CharacterEvent,
  reducedMotion: boolean,
): BehaviorReaction {
  let motion: BehaviorReaction["motion"];
  switch (event.kind) {
    case "turnCompleted":
    case "exceptionalSuccess":
      motion = "nod";
      break;
    case "turnInterrupted":
    case "turnFailed":
      motion = "head_shake";
      break;
    case "requestArrived":
      motion = "nod";
      break;
  }

  if (reducedMotion && motion !== "nod") {
    motion = "nod";
  }
  return { motion, restrained: reducedMotion };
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
