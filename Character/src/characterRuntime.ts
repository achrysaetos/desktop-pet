import type { AmbientConfiguration, AmbientFrame } from "./ambientScheduler";
import {
  AdaptiveFrameLoop,
  BROWSER_FRAME_SCHEDULER,
  type FrameClock,
  type FrameScheduler,
} from "./adaptiveFrameLoop";
import type { AvatarSwitchResult } from "./animationController";
import { BehaviorTuning } from "./behaviorTuning";
import type { CharacterAvatar, CharacterScale } from "./protocol";
import {
  parseCharacterEvent,
  parseCharacterSnapshot,
  parsePointer,
  type CharacterEvent,
  type CharacterSnapshot,
  type NormalizedPointer,
} from "./protocol";

export interface RuntimeDirector {
  readonly hasActiveReaction: boolean;
  prepareSnapshot(snapshot: CharacterSnapshot): void;
  setSnapshot(snapshot: CharacterSnapshot): boolean;
  replaySnapshot(snapshot: CharacterSnapshot): boolean;
  dispatchEvent(event: CharacterEvent, expiresAtMilliseconds: number): boolean;
  setPointer(pointer: NormalizedPointer | null): void;
  suspend(): void;
  resume(): void;
  tick(delta: number, ambient: AmbientFrame): void;
  dispose(): void;
}

export interface RuntimeAmbient {
  configure(configuration: AmbientConfiguration): void;
  reset(): void;
  tick(): AmbientFrame;
  dispose(): void;
}

export interface RuntimePlayback {
  initialize(avatar: CharacterAvatar): Promise<AvatarSwitchResult>;
  switchAvatar(avatar: CharacterAvatar): Promise<AvatarSwitchResult>;
  setReducedMotion(reducedMotion: boolean): void;
  update(delta: number): void;
  resetSpringBones(): void;
  dispose(): void;
}

export interface RuntimeView {
  readonly canvas: EventTarget;
  setScale(scale: CharacterScale): void;
  render(): void;
  reframe(): void;
  dispose(): void;
}

export interface VisibilitySource extends EventTarget {
  readonly hidden: boolean;
}

export type NativeCallback =
  | "ready"
  | "loadFailed"
  | "contextLost"
  | "contextRestored"
  | "reactionCompleted";

export type NativeNotifier = (callback: NativeCallback, detail?: string) => void;

export interface ProductionCharacterRuntimeOptions {
  director: RuntimeDirector;
  ambient: RuntimeAmbient;
  playback: RuntimePlayback;
  view: RuntimeView;
  page: VisibilitySource;
  nativeNotify: NativeNotifier;
  frameClock?: FrameClock;
  wallClock?: WallClock;
  frameScheduler?: FrameScheduler;
}

export interface WallClock {
  nowMilliseconds(): bigint;
}

const DEFAULT_CLOCK: FrameClock = {
  nowMilliseconds: () => performance.now(),
};
const DEFAULT_WALL_CLOCK: WallClock = {
  nowMilliseconds: () => BigInt(Math.trunc(Date.now())),
};
const INERT_FRAME_SCHEDULER: FrameScheduler = {
  request: () => 0,
  cancel: () => undefined,
};

export class ProductionCharacterRuntime {
  private readonly loop: AdaptiveFrameLoop;
  private readonly monotonicClock: FrameClock;
  private readonly wallClock: WallClock;
  private currentEpoch: bigint | null = null;
  private currentRevision: bigint | null = null;
  private highestSequence: bigint | null = null;
  private latestSnapshot: CharacterSnapshot | null = null;
  private latestPointer: NormalizedPointer | null = null;
  private latestAcceptedEvent: CharacterEvent | null = null;
  private pendingEvent: PendingRuntimeEvent | null = null;
  private pendingRecoveryEvent: CharacterEvent | null = null;
  private allowedRecoveryEventRetry: CharacterEvent | null = null;
  private playbackReconciliation: Promise<void> | null = null;
  private playbackReady = false;
  private currentAvatar: CharacterAvatar | null = null;
  private rejectedAvatar: CharacterAvatar | null = null;
  private hydrated = false;
  private replayRevision: bigint | null = null;
  private suppressResumeReset = false;
  private recoveryAwaitingReplay = false;
  private paused = false;
  private disposed = false;

  public constructor(private readonly options: ProductionCharacterRuntimeOptions) {
    this.monotonicClock = options.frameClock ?? DEFAULT_CLOCK;
    this.wallClock = options.wallClock ?? DEFAULT_WALL_CLOCK;
    const scheduler = options.frameScheduler
      ?? (typeof window === "undefined"
        ? INERT_FRAME_SCHEDULER
        : BROWSER_FRAME_SCHEDULER);
    this.loop = new AdaptiveFrameLoop({
      clock: this.monotonicClock,
      scheduler,
      hasContinuousActivity: () => options.director.hasActiveReaction,
      onFrame: this.renderFrame,
      onResume: () => {
        this.options.ambient.reset();
        if (!this.suppressResumeReset) {
          this.options.playback.resetSpringBones();
        }
        if (!this.recoveryAwaitingReplay) {
          this.options.director.resume();
        }
      },
    });
    options.view.canvas.addEventListener("webglcontextlost", this.contextLost);
    options.view.canvas.addEventListener("webglcontextrestored", this.contextRestored);
    options.page.addEventListener("visibilitychange", this.visibilityChanged);
    if (options.page.hidden) {
      options.director.suspend();
    }
    this.loop.setVisible(!options.page.hidden);
  }

  public get framesPerSecond(): number {
    return this.loop.currentFramesPerSecond;
  }

  public async setSnapshot(value: unknown): Promise<boolean> {
    if (this.disposed) {
      return false;
    }
    const snapshot = parseCharacterSnapshot(value);
    if (snapshot === null) {
      return false;
    }

    if (
      this.currentEpoch !== null &&
      snapshot.contextEpoch < this.currentEpoch
    ) {
      return false;
    }
    const epochChanged = this.currentEpoch !== null &&
      snapshot.contextEpoch !== this.currentEpoch;
    const pendingEpochMismatch = this.currentEpoch === null &&
      this.pendingEvent !== null &&
      this.pendingEvent.event.contextEpoch !== snapshot.contextEpoch;

    let replay = false;
    if (!epochChanged && this.currentRevision !== null) {
      if (snapshot.revision < this.currentRevision) {
        return false;
      }
      if (snapshot.revision === this.currentRevision) {
        if (this.replayRevision !== snapshot.revision) {
          return false;
        }
        replay = true;
        this.replayRevision = null;
      } else {
        this.replayRevision = null;
      }
    }

    if (epochChanged || pendingEpochMismatch) {
      this.highestSequence = null;
      this.latestAcceptedEvent = null;
      this.pendingEvent = null;
      this.clearRecoveryEventRetry();
    }
    if (epochChanged) {
      this.currentRevision = null;
      this.latestPointer = null;
      this.options.director.setPointer(null);
      this.hydrated = false;
      this.replayRevision = null;
      this.rejectedAvatar = null;
    }

    this.options.director.prepareSnapshot(snapshot);

    this.currentEpoch = snapshot.contextEpoch;
    this.currentRevision = snapshot.revision;
    this.latestSnapshot = snapshot;
    if (
      this.rejectedAvatar !== null &&
      snapshot.avatar !== this.rejectedAvatar
    ) {
      this.rejectedAvatar = null;
    }
    this.options.ambient.configure({
      speaking: snapshot.isStreaming,
    });
    this.options.playback.setReducedMotion(snapshot.reducedMotion);
    this.options.view.setScale(snapshot.scale);
    if (snapshot.renderPolicy === "suspended") {
      this.clearPointer();
      this.options.director.suspend();
    }
    this.loop.setPolicy(snapshot.renderPolicy);
    this.loop.noteActivity();

    try {
      await this.ensurePlayback();
    } catch (error) {
      if (this.latestSnapshot !== snapshot) {
        return true;
      }
      if (this.playbackReady && this.currentAvatar !== null) {
        this.rejectedAvatar = snapshot.avatar;
      } else {
        const detail = error instanceof Error
          ? error.message
          : "Unable to load character";
        this.options.nativeNotify("loadFailed", detail);
        return false;
      }
    }

    if (this.disposed) {
      return false;
    }
    if (this.latestSnapshot !== snapshot) {
      return true;
    }

    const applied = replay
      ? this.options.director.replaySnapshot(snapshot)
      : this.options.director.setSnapshot(snapshot);
    if (!applied) {
      return false;
    }
    if (replay) {
      this.allowedRecoveryEventRetry = this.pendingRecoveryEvent;
      this.pendingRecoveryEvent = null;
    } else {
      this.clearRecoveryEventRetry();
    }
    if (this.recoveryAwaitingReplay) {
      this.recoveryAwaitingReplay = false;
      if (this.loop.currentFramesPerSecond > 0) {
        this.options.director.resume();
      }
    }
    this.hydrated = true;
    this.options.director.setPointer(this.latestPointer);
    const pending = this.pendingEvent;
    this.pendingEvent = null;
    if (pending !== null) {
      this.options.director.dispatchEvent(
        pending.event,
        pending.expiresAtMilliseconds,
      );
    }
    return true;
  }

  public dispatchEvent(value: unknown): boolean {
    if (this.disposed) {
      return false;
    }
    const event = parseCharacterEvent(value);
    if (
      event === null ||
      (this.currentEpoch !== null && event.contextEpoch !== this.currentEpoch)
    ) {
      return false;
    }
    if (
      this.highestSequence !== null &&
      event.sequence <= this.highestSequence
    ) {
      if (
        event.sequence === this.highestSequence &&
        this.allowedRecoveryEventRetry !== null &&
        sameCharacterEvent(event, this.allowedRecoveryEventRetry)
      ) {
        this.allowedRecoveryEventRetry = null;
        return true;
      }
      return false;
    }
    this.clearRecoveryEventRetry();
    this.highestSequence = event.sequence;
    const expiry = this.expiryForEvent(event);
    if (
      expiry === null ||
      this.continuityIsStopped()
    ) {
      return true;
    }
    this.latestAcceptedEvent = event;
    this.loop.noteActivity();
    if (!this.hydrated) {
      this.pendingEvent = {
        event,
        expiresAtMilliseconds: expiry,
      };
      return true;
    }
    this.options.director.dispatchEvent(event, expiry);
    return true;
  }

  public setPointer(value: unknown): boolean {
    if (this.disposed) {
      return false;
    }
    const pointer = parsePointer(value);
    if (pointer === undefined) {
      return false;
    }
    if (this.continuityIsStopped()) {
      this.clearPointer();
      return true;
    }
    this.latestPointer = pointer;
    this.options.director.setPointer(pointer);
    this.loop.noteActivity();
    return true;
  }

  public setPaused(paused: boolean): void {
    this.paused = paused;
    if (paused) {
      this.clearPointer();
      this.options.director.suspend();
    }
    this.loop.setPaused(paused);
  }

  public noteAnimationTransition(): void {
    this.loop.noteActivity();
  }

  public dispose(): void {
    if (this.disposed) {
      return;
    }
    this.disposed = true;
    this.options.view.canvas.removeEventListener("webglcontextlost", this.contextLost);
    this.options.view.canvas.removeEventListener("webglcontextrestored", this.contextRestored);
    this.options.page.removeEventListener("visibilitychange", this.visibilityChanged);
    this.loop.dispose();
    this.options.ambient.dispose();
    this.options.director.dispose();
    this.options.playback.dispose();
    this.options.view.dispose();
    this.latestSnapshot = null;
    this.latestPointer = null;
    this.latestAcceptedEvent = null;
    this.pendingEvent = null;
    this.currentEpoch = null;
    this.clearRecoveryEventRetry();
  }

  private async ensurePlayback(): Promise<void> {
    while (
      !this.disposed &&
      this.latestSnapshot !== null &&
      this.latestSnapshot.avatar !== this.rejectedAvatar &&
      (!this.playbackReady || this.currentAvatar !== this.latestSnapshot.avatar)
    ) {
      if (this.playbackReconciliation === null) {
        const reconciliation = this.reconcilePlayback();
        const tracked = reconciliation.finally(() => {
          if (this.playbackReconciliation === tracked) {
            this.playbackReconciliation = null;
          }
        });
        this.playbackReconciliation = tracked;
      }
      await this.playbackReconciliation;
    }
  }

  private async reconcilePlayback(): Promise<void> {
    while (!this.disposed && this.latestSnapshot !== null) {
      const avatar = this.latestSnapshot.avatar;
      try {
        const result = !this.playbackReady
          ? await this.options.playback.initialize(avatar)
          : this.currentAvatar === avatar
            ? "applied"
            : await this.options.playback.switchAvatar(avatar);
        if (result === "applied") {
          this.playbackReady = true;
          this.currentAvatar = avatar;
        }
      } catch (error) {
        if (this.latestSnapshot?.avatar !== avatar) {
          continue;
        }
        throw error;
      }

      if (
        this.playbackReady &&
        this.currentAvatar === this.latestSnapshot?.avatar
      ) {
        return;
      }
    }
  }

  private readonly renderFrame = (delta: number): void => {
    const ambient = this.options.ambient.tick();
    this.options.director.tick(delta, ambient);
    this.options.playback.update(delta);
    this.options.view.render();
  };

  private readonly contextLost = (event: Event): void => {
    event.preventDefault();
    this.pendingRecoveryEvent = this.latestAcceptedEvent;
    this.allowedRecoveryEventRetry = null;
    this.clearPointer();
    this.recoveryAwaitingReplay = true;
    this.options.director.suspend();
    this.loop.setContextLost(true);
    this.options.nativeNotify("contextLost");
  };

  private readonly contextRestored = (): void => {
    this.clearPointer();
    this.options.view.reframe();
    this.options.playback.resetSpringBones();
    this.replayRevision = this.currentRevision;
    this.suppressResumeReset = true;
    this.loop.setContextLost(false);
    this.suppressResumeReset = false;
    this.options.nativeNotify("contextRestored");
  };

  private clearPointer(): void {
    this.latestPointer = null;
    this.options.director.setPointer(null);
  }

  private continuityIsStopped(): boolean {
    return this.latestSnapshot?.renderPolicy === "suspended" ||
      this.recoveryAwaitingReplay ||
      this.options.page.hidden ||
      this.paused ||
      (this.hydrated && this.loop.currentFramesPerSecond === 0);
  }

  private clearRecoveryEventRetry(): void {
    this.pendingRecoveryEvent = null;
    this.allowedRecoveryEventRetry = null;
  }

  private expiryForEvent(event: CharacterEvent): number | null {
    const wallNow = this.wallClock.nowMilliseconds();
    if (event.occurredAtMilliseconds > wallNow) {
      return null;
    }
    const maximumAge = BigInt(
      event.kind === "requestArrived"
        ? BehaviorTuning.director.requestMaximumAgeMilliseconds
        : BehaviorTuning.director.terminalMaximumAgeMilliseconds,
    );
    const age = wallNow - event.occurredAtMilliseconds;
    if (age > maximumAge) {
      return null;
    }
    return this.monotonicClock.nowMilliseconds() + Number(maximumAge - age);
  }

  private readonly visibilityChanged = (): void => {
    if (this.options.page.hidden) {
      this.clearPointer();
      this.options.director.suspend();
    }
    this.loop.setVisible(!this.options.page.hidden);
  };
}

interface PendingRuntimeEvent {
  event: CharacterEvent;
  expiresAtMilliseconds: number;
}

function sameCharacterEvent(
  left: CharacterEvent,
  right: CharacterEvent,
): boolean {
  return left.protocolVersion === right.protocolVersion &&
    left.sequence === right.sequence &&
    left.contextEpoch === right.contextEpoch &&
    left.occurredAtMilliseconds === right.occurredAtMilliseconds &&
    left.importance === right.importance &&
    left.kind === right.kind &&
    (
      left.kind !== "turnCompleted" ||
      (
        right.kind === "turnCompleted" &&
        left.completion === right.completion
      )
    );
}
