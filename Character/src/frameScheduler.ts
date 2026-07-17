const NORMAL_FRAME_INTERVAL = 1_000 / 30;
const INTERACTION_FRAME_INTERVAL = 1_000 / 60;
const REDUCED_MOTION_FRAME_INTERVAL = 1_000 / 20;
const INTERACTION_BOOST_MILLISECONDS = 1_000;
const MAXIMUM_DELTA_SECONDS = 0.1;
const TIMING_TOLERANCE_MILLISECONDS = 0.5;

export interface AnimationFrameDriver {
  request(callback: FrameRequestCallback): number;
  cancel(id: number): void;
}

export interface FrameSchedulerMetrics {
  renderedFrames: number;
  skippedFrames: number;
  contextLosses: number;
}

export class AdaptiveFrameScheduler {
  private nativeVisible = true;
  private documentVisible = true;
  private contextAvailable = true;
  private reduceMotion = false;
  private disposed = false;
  private callback: ((delta: number) => void) | null = null;
  private requestID: number | null = null;
  private lastRenderedAt: number | null = null;
  private interactionBoostUntil = Number.NEGATIVE_INFINITY;
  private counters: FrameSchedulerMetrics = {
    renderedFrames: 0,
    skippedFrames: 0,
    contextLosses: 0,
  };

  public constructor(
    private readonly driver: AnimationFrameDriver = browserFrameDriver(),
  ) {}

  public get metrics(): FrameSchedulerMetrics {
    return { ...this.counters };
  }

  public start(callback: (delta: number) => void): void {
    if (this.disposed) {
      return;
    }
    this.callback = callback;
    this.reconcile();
  }

  public setNativeVisible(visible: boolean): void {
    this.nativeVisible = visible;
    this.reconcile();
  }

  public setDocumentVisible(visible: boolean): void {
    this.documentVisible = visible;
    this.reconcile();
  }

  public setContextAvailable(available: boolean): void {
    if (this.contextAvailable && !available) {
      this.counters.contextLosses += 1;
    }
    this.contextAvailable = available;
    this.reconcile();
  }

  public setReduceMotion(reduceMotion: boolean): void {
    this.reduceMotion = reduceMotion;
  }

  public noteInteraction(now = performance.now()): void {
    this.interactionBoostUntil = Math.max(
      this.interactionBoostUntil,
      now + INTERACTION_BOOST_MILLISECONDS,
    );
  }

  public dispose(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.callback = null;
    this.cancelPendingFrame();
    this.lastRenderedAt = null;
  }

  private readonly tick = (timestamp: number): void => {
    this.requestID = null;
    if (!this.shouldRun || this.callback === null) {
      return;
    }

    if (this.lastRenderedAt === null) {
      this.lastRenderedAt = timestamp;
      this.counters.renderedFrames += 1;
      this.callback(0);
    } else {
      const elapsed = timestamp - this.lastRenderedAt;
      if (
        elapsed + TIMING_TOLERANCE_MILLISECONDS >=
        this.frameInterval(timestamp)
      ) {
        this.lastRenderedAt = timestamp;
        this.counters.renderedFrames += 1;
        this.callback(
          Math.min(
            Math.max(0, elapsed / 1_000),
            MAXIMUM_DELTA_SECONDS,
          ),
        );
      } else {
        this.counters.skippedFrames += 1;
      }
    }
    this.scheduleFrame();
  };

  private get shouldRun(): boolean {
    return (
      !this.disposed &&
      this.callback !== null &&
      this.nativeVisible &&
      this.documentVisible &&
      this.contextAvailable
    );
  }

  private frameInterval(timestamp: number): number {
    if (this.reduceMotion) {
      return REDUCED_MOTION_FRAME_INTERVAL;
    }
    return timestamp < this.interactionBoostUntil
      ? INTERACTION_FRAME_INTERVAL
      : NORMAL_FRAME_INTERVAL;
  }

  private reconcile(): void {
    if (this.shouldRun) {
      this.scheduleFrame();
    } else {
      this.cancelPendingFrame();
      this.lastRenderedAt = null;
    }
  }

  private scheduleFrame(): void {
    if (this.requestID === null && this.shouldRun) {
      this.requestID = this.driver.request(this.tick);
    }
  }

  private cancelPendingFrame(): void {
    if (this.requestID === null) {
      return;
    }
    this.driver.cancel(this.requestID);
    this.requestID = null;
  }
}

function browserFrameDriver(): AnimationFrameDriver {
  return {
    request: (callback) => window.requestAnimationFrame(callback),
    cancel: (id) => window.cancelAnimationFrame(id),
  };
}
