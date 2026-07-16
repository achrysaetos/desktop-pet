import type { AmbientConfiguration, AmbientFrame } from "./ambientScheduler";
import {
  AdaptiveFrameLoop,
  BROWSER_FRAME_SCHEDULER,
  type FrameClock,
  type FrameScheduler,
} from "./adaptiveFrameLoop";
import type { AvatarSwitchResult } from "./animationController";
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
  setSnapshot(snapshot: CharacterSnapshot): boolean;
  replaySnapshot(snapshot: CharacterSnapshot): boolean;
  dispatchEvent(event: CharacterEvent): boolean;
  setPointer(pointer: NormalizedPointer | null): void;
  tick(delta: number, ambient: AmbientFrame): void;
  dispose(): void;
}

export interface RuntimeAmbient {
  configure(configuration: AmbientConfiguration): void;
  tick(): AmbientFrame;
  dispose(): void;
}

export interface RuntimePlayback {
  initialize(avatar: CharacterAvatar): Promise<AvatarSwitchResult>;
  switchAvatar(avatar: CharacterAvatar): Promise<AvatarSwitchResult>;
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
  frameScheduler?: FrameScheduler;
}

const DEFAULT_CLOCK: FrameClock = {
  nowMilliseconds: () => performance.now(),
};
const INERT_FRAME_SCHEDULER: FrameScheduler = {
  request: () => 0,
  cancel: () => undefined,
};

export class ProductionCharacterRuntime {
  private readonly loop: AdaptiveFrameLoop;
  private currentRevision: bigint | null = null;
  private highestSequence: bigint | null = null;
  private latestSnapshot: CharacterSnapshot | null = null;
  private latestPointer: NormalizedPointer | null = null;
  private pendingEvent: CharacterEvent | null = null;
  private initialization: Promise<void> | null = null;
  private playbackReady = false;
  private currentAvatar: CharacterAvatar | null = null;
  private hydrated = false;
  private readyNotified = false;
  private allowSameRevisionReplay = false;
  private suppressResumeReset = false;
  private disposed = false;

  public constructor(private readonly options: ProductionCharacterRuntimeOptions) {
    const scheduler = options.frameScheduler
      ?? (typeof window === "undefined"
        ? INERT_FRAME_SCHEDULER
        : BROWSER_FRAME_SCHEDULER);
    this.loop = new AdaptiveFrameLoop({
      clock: options.frameClock ?? DEFAULT_CLOCK,
      scheduler,
      onFrame: this.renderFrame,
      onResume: () => {
        if (!this.suppressResumeReset) {
          this.options.playback.resetSpringBones();
        }
      },
    });
    options.view.canvas.addEventListener("webglcontextlost", this.contextLost);
    options.view.canvas.addEventListener("webglcontextrestored", this.contextRestored);
    options.page.addEventListener("visibilitychange", this.visibilityChanged);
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

    let replay = false;
    if (this.currentRevision !== null) {
      if (snapshot.revision < this.currentRevision) {
        return false;
      }
      if (snapshot.revision === this.currentRevision) {
        if (!this.allowSameRevisionReplay) {
          return false;
        }
        replay = true;
        this.allowSameRevisionReplay = false;
      }
    }

    this.currentRevision = snapshot.revision;
    this.latestSnapshot = snapshot;
    this.options.ambient.configure({
      reducedMotion: snapshot.reducedMotion,
      speaking: snapshot.isStreaming,
    });
    this.options.view.setScale(snapshot.scale);
    this.loop.setPolicy(snapshot.renderPolicy);
    this.loop.noteActivity();

    try {
      await this.ensurePlayback(snapshot.avatar);
    } catch (error) {
      const detail = error instanceof Error ? error.message : "Unable to load character";
      this.options.nativeNotify("loadFailed", detail);
      return false;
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
    this.hydrated = true;
    this.options.director.setPointer(this.latestPointer);
    const pending = this.pendingEvent;
    this.pendingEvent = null;
    if (pending !== null) {
      this.options.director.dispatchEvent(pending);
    }
    if (!this.readyNotified) {
      this.readyNotified = true;
      this.options.nativeNotify("ready");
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
      (this.highestSequence !== null && event.sequence <= this.highestSequence)
    ) {
      return false;
    }
    this.highestSequence = event.sequence;
    this.loop.noteActivity();
    if (!this.hydrated) {
      this.pendingEvent = event;
      return true;
    }
    return this.options.director.dispatchEvent(event);
  }

  public setPointer(value: unknown): boolean {
    if (this.disposed) {
      return false;
    }
    const pointer = parsePointer(value);
    if (pointer === undefined) {
      return false;
    }
    this.latestPointer = pointer;
    this.options.director.setPointer(pointer);
    this.loop.noteActivity();
    return true;
  }

  public setPaused(paused: boolean): void {
    this.loop.setPaused(paused);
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
    this.pendingEvent = null;
  }

  private async ensurePlayback(avatar: CharacterAvatar): Promise<void> {
    if (!this.playbackReady) {
      if (this.initialization === null) {
        const initialAvatar = avatar;
        this.initialization = this.options.playback.initialize(initialAvatar).then((result) => {
          if (result === "applied") {
            this.playbackReady = true;
            this.currentAvatar = initialAvatar;
          }
        });
      }
      await this.initialization;
    }

    if (this.playbackReady && this.currentAvatar !== avatar) {
      const result = await this.options.playback.switchAvatar(avatar);
      if (result === "applied") {
        this.currentAvatar = avatar;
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
    this.loop.setContextLost(true);
    this.options.nativeNotify("contextLost");
  };

  private readonly contextRestored = (): void => {
    this.options.view.reframe();
    this.options.playback.resetSpringBones();
    this.allowSameRevisionReplay = this.currentRevision !== null;
    this.suppressResumeReset = true;
    this.loop.setContextLost(false);
    this.suppressResumeReset = false;
    this.options.nativeNotify("contextRestored");
  };

  private readonly visibilityChanged = (): void => {
    this.loop.setVisible(!this.options.page.hidden);
  };
}
