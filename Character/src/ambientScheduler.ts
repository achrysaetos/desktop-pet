export interface AmbientClock {
  nowMilliseconds(): number;
}

export interface PhysiologyFrame {
  blinkWeight: number;
  vowelWeight: number;
}

export interface AmbientConfiguration {
  reducedMotion: boolean;
  speaking: boolean;
}

export class AmbientScheduler {
  private configuration: AmbientConfiguration = {
    reducedMotion: false,
    speaking: false,
  };
  private nextBlinkAt: number;
  private disposed = false;

  public constructor(
    private readonly clock: AmbientClock,
    private readonly random: () => number,
  ) {
    const now = this.clock.nowMilliseconds();
    this.nextBlinkAt = now + this.randomRange(4_000, 8_000);
  }

  public configure(configuration: AmbientConfiguration): void {
    this.configuration = { ...configuration };
  }

  public tick(): PhysiologyFrame {
    if (this.disposed) {
      return EMPTY_FRAME;
    }

    const now = this.clock.nowMilliseconds();
    const blinkWeight = this.blinkWeight(now);
    const vowelWeight = this.configuration.speaking
      ? this.randomRange(0.15, 0.3)
      : 0;
    return { blinkWeight, vowelWeight };
  }

  public reset(): void {
    if (this.disposed) {
      return;
    }
    const now = this.clock.nowMilliseconds();
    this.nextBlinkAt = now + this.randomRange(4_000, 8_000);
  }

  public dispose(): void {
    this.disposed = true;
  }

  private blinkWeight(now: number): number {
    const elapsed = now - this.nextBlinkAt;
    if (elapsed < 0) {
      return 0;
    }
    if (elapsed < 90) {
      return elapsed / 90;
    }
    if (elapsed < 120) {
      return 1;
    }
    if (elapsed < 240) {
      return 1 - (elapsed - 120) / 120;
    }

    this.nextBlinkAt = now + this.randomRange(4_000, 8_000);
    return 0;
  }

  private randomRange(minimum: number, maximum: number): number {
    return minimum + (maximum - minimum) * this.randomUnit();
  }

  private randomUnit(): number {
    return Math.min(1, Math.max(0, this.random()));
  }
}

const EMPTY_FRAME: PhysiologyFrame = {
  blinkWeight: 0,
  vowelWeight: 0,
};
