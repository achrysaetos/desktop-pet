import {
  BehaviorTuning,
  type PhysiologyTuning,
} from "./behaviorTuning";
import type { SemanticAttentionCategory } from "./attention";

export interface AmbientClock {
  nowMilliseconds(): number;
}

export interface AmbientFrame {
  blinkWeight: number;
  vowelWeight: number;
}

export interface AmbientConfiguration {
  speaking: boolean;
}

export class AmbientScheduler {
  private configuration: AmbientConfiguration = {
    speaking: false,
  };
  private nextBlinkAt: number;
  private blinkStartedAt: number | null = null;
  private attentionCategory: SemanticAttentionCategory | null = null;
  private mouthWeight = 0;
  private mouthTarget = 0;
  private mouthUpdatedAt: number;
  private nextMouthTargetAt = Number.POSITIVE_INFINITY;
  private lastObservedAt: number;
  private disposed = false;

  public constructor(
    private readonly clock: AmbientClock,
    private readonly random: () => number,
    private readonly tuning: PhysiologyTuning = BehaviorTuning.physiology,
  ) {
    const candidate = this.clock.nowMilliseconds();
    const now = Number.isFinite(candidate) ? candidate : 0;
    this.lastObservedAt = now;
    this.mouthUpdatedAt = now;
    this.nextBlinkAt = now + this.randomRange(
      this.tuning.blinkMinimumMilliseconds,
      this.tuning.blinkMaximumMilliseconds,
    );
  }

  public configure(configuration: AmbientConfiguration): void {
    if (this.disposed) {
      return;
    }
    const now = this.currentTime();
    this.advanceMouth(now);
    const speakingChanged = configuration.speaking !== this.configuration.speaking;
    this.configuration = { ...configuration };
    if (!speakingChanged) {
      return;
    }
    if (configuration.speaking) {
      this.sampleMouthTarget(now);
    } else {
      this.mouthTarget = 0;
      this.nextMouthTargetAt = Number.POSITIVE_INFINITY;
    }
  }

  public noteAttentionCategory(category: SemanticAttentionCategory): void {
    if (this.disposed || category === this.attentionCategory) {
      return;
    }
    const hadCategory = this.attentionCategory !== null;
    this.attentionCategory = category;
    if (!hadCategory) {
      return;
    }

    const now = this.currentTime();
    this.blinkWeight(now);
    if (this.blinkStartedAt === null) {
      this.blinkStartedAt = now;
    }
  }

  public tick(): AmbientFrame {
    if (this.disposed) {
      return EMPTY_FRAME;
    }

    const now = this.currentTime();
    this.advanceMouth(now);
    return {
      blinkWeight: this.blinkWeight(now),
      vowelWeight: this.mouthWeight,
    };
  }

  public reset(): void {
    if (this.disposed) {
      return;
    }
    const now = this.currentTime();
    this.blinkStartedAt = null;
    this.nextBlinkAt = now + this.randomRange(
      this.tuning.blinkMinimumMilliseconds,
      this.tuning.blinkMaximumMilliseconds,
    );
    this.mouthWeight = 0;
    this.mouthTarget = 0;
    this.mouthUpdatedAt = now;
    this.nextMouthTargetAt = Number.POSITIVE_INFINITY;
    if (this.configuration.speaking) {
      this.sampleMouthTarget(now);
    }
  }

  public dispose(): void {
    this.disposed = true;
    this.blinkStartedAt = null;
    this.mouthWeight = 0;
    this.mouthTarget = 0;
    this.nextMouthTargetAt = Number.POSITIVE_INFINITY;
  }

  private blinkWeight(now: number): number {
    if (this.blinkStartedAt === null) {
      if (now < this.nextBlinkAt) {
        return 0;
      }
      this.blinkStartedAt = this.nextBlinkAt;
    }

    const elapsed = now - this.blinkStartedAt;
    const holdEndsAt = this.tuning.blinkAttackMilliseconds +
      this.tuning.blinkHoldMilliseconds;
    const blinkEndsAt = holdEndsAt + this.tuning.blinkDecayMilliseconds;
    if (elapsed < this.tuning.blinkAttackMilliseconds) {
      return Math.max(0, elapsed / this.tuning.blinkAttackMilliseconds);
    }
    if (elapsed < holdEndsAt) {
      return 1;
    }
    if (elapsed < blinkEndsAt) {
      return 1 - (elapsed - holdEndsAt) / this.tuning.blinkDecayMilliseconds;
    }

    this.blinkStartedAt = null;
    this.nextBlinkAt = now + this.randomRange(
      this.tuning.blinkMinimumMilliseconds,
      this.tuning.blinkMaximumMilliseconds,
    );
    return 0;
  }

  private advanceMouth(now: number): void {
    if (now <= this.mouthUpdatedAt) {
      this.mouthUpdatedAt = now;
      return;
    }

    let cursor = this.mouthUpdatedAt;
    while (cursor < now) {
      const segmentEnd = this.configuration.speaking
        ? Math.min(now, this.nextMouthTargetAt)
        : now;
      this.mouthWeight = approachExponentially(
        this.mouthWeight,
        this.mouthTarget,
        segmentEnd - cursor,
        this.configuration.speaking
          ? this.tuning.mouthAttackMilliseconds
          : this.tuning.mouthDecayMilliseconds,
      );
      cursor = segmentEnd;
      if (
        this.configuration.speaking &&
        cursor >= this.nextMouthTargetAt
      ) {
        this.sampleMouthTarget(cursor);
      }
    }
    this.mouthUpdatedAt = now;
  }

  private sampleMouthTarget(now: number): void {
    this.mouthTarget = this.randomRange(
      this.tuning.mouthWeightMinimum,
      this.tuning.mouthWeightMaximum,
    );
    this.nextMouthTargetAt = now + this.randomRange(
      this.tuning.mouthTargetMinimumMilliseconds,
      this.tuning.mouthTargetMaximumMilliseconds,
    );
  }

  private randomRange(minimum: number, maximum: number): number {
    return minimum + (maximum - minimum) * this.randomUnit();
  }

  private randomUnit(): number {
    const value = this.random();
    return Number.isFinite(value) ? Math.min(1, Math.max(0, value)) : 0;
  }

  private currentTime(): number {
    const candidate = this.clock.nowMilliseconds();
    if (!Number.isFinite(candidate) || candidate < this.lastObservedAt) {
      return this.lastObservedAt;
    }
    this.lastObservedAt = candidate;
    return candidate;
  }
}

function approachExponentially(
  current: number,
  target: number,
  elapsedMilliseconds: number,
  timeConstantMilliseconds: number,
): number {
  if (elapsedMilliseconds <= 0) {
    return current;
  }
  const factor = 1 - Math.exp(-elapsedMilliseconds / timeConstantMilliseconds);
  return current + (target - current) * factor;
}

const EMPTY_FRAME: AmbientFrame = {
  blinkWeight: 0,
  vowelWeight: 0,
};
