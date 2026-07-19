import type {
  AnimationAction,
  AnimationClip,
  AnimationMixer,
  Object3D,
  Scene,
} from "three";
import type { VRM } from "@pixiv/three-vrm";
import type { VRMAnimation } from "@pixiv/three-vrm-animation";
import type { MotionAssetLoading } from "./assetRepository";

import { LoopOnce, LoopRepeat } from "three";

import {
  PERSISTENT_MOTION_ID,
  motionDefinition,
  type AvatarId,
  type MotionId,
} from "./catalog";

export type AvatarSwitchResult = "applied" | "superseded";
export type MotionPlaybackResult = "started" | "unavailable" | "superseded";

export interface AnimationAssets extends MotionAssetLoading {
  loadAvatar(id: AvatarId): Promise<VRM>;
}

export interface PlaybackAdapters {
  prepareVrm(vrm: VRM): void;
  createMixer(root: Object3D): AnimationMixer;
  createClip(
    id: MotionId,
    animation: VRMAnimation,
    vrm: VRM,
  ): AnimationClip;
  disposeVrm(vrm: VRM): void;
}

export interface ControllerSnapshot {
  avatar: AvatarId | null;
  requestedAvatar: AvatarId | null;
  motion: MotionId | null;
  loading: boolean;
  error: string | null;
}

export interface AnimationControllerOptions {
  scene: Scene;
  assets: AnimationAssets;
  adapters: PlaybackAdapters;
  onStateChange?: (snapshot: ControllerSnapshot) => void;
  preflightAvatar?: (vrm: VRM) => void;
  onTransitionStarted?: (motion: MotionId) => void;
  applyBehavior?: (vrm: VRM, delta: number) => void;
}

interface PlaybackBundle {
  vrm: VRM;
  mixer: AnimationMixer;
  clips: Map<MotionId, AnimationClip>;
  actions: Map<MotionId, AnimationAction>;
  unavailableMotions: Set<MotionId>;
  finishedListener: (event: { action: AnimationAction }) => void;
}

interface AvatarRequest {
  id: AvatarId;
  promise: Promise<AvatarSwitchResult>;
}

interface ActiveFade {
  source: AnimationAction;
  target: AnimationAction;
  targetId: MotionId;
  remaining: number;
}

interface ActiveOneShot {
  action: AnimationAction;
  generation: number;
  returnTo: MotionId;
  onFinished?: () => void;
}

interface QueuedReturn {
  generation: number;
  motion: MotionId;
  onFinished?: () => void;
}

interface MotionRequest {
  id: MotionId;
  onFinished?: () => void;
  onStarted?: () => void;
}

export class AnimationController {
  private state: ControllerSnapshot = {
    avatar: null,
    requestedAvatar: null,
    motion: null,
    loading: false,
    error: null,
  };
  private bootstrapLoaded = false;
  private bundle: PlaybackBundle | null = null;
  private avatarGeneration = 0;
  private avatarRequest: AvatarRequest | null = null;
  private fade: ActiveFade | null = null;
  private pendingRequest: MotionRequest | null = null;
  private motionRequestGeneration = 0;
  private playbackGeneration = 0;
  private persistentMotion: MotionId = PERSISTENT_MOTION_ID;
  private oneShot: ActiveOneShot | null = null;
  private queuedReturn: QueuedReturn | null = null;
  private disposed = false;

  public constructor(private readonly options: AnimationControllerOptions) {}

  public get snapshot(): ControllerSnapshot {
    return { ...this.state };
  }

  public async initialize(id: AvatarId): Promise<AvatarSwitchResult> {
    if (this.disposed) {
      throw new Error("AnimationController is disposed");
    }
    this.updateState({
      requestedAvatar: id,
      loading: true,
      error: null,
    });

    try {
      await this.options.assets.loadBootstrap();
      this.bootstrapLoaded = true;
      return await this.switchAvatar(id);
    } catch (error) {
      this.updateState({
        requestedAvatar: null,
        loading: false,
        error: error instanceof Error ? error.message : "Unable to initialize",
      });
      throw error;
    }
  }

  public switchAvatar(id: AvatarId): Promise<AvatarSwitchResult> {
    if (this.disposed) {
      return Promise.resolve("superseded");
    }
    if (!this.bootstrapLoaded) {
      return Promise.reject(
        new Error("AnimationController must be initialized first"),
      );
    }

    if (this.state.avatar === id && this.bundle !== null) {
      this.avatarGeneration += 1;
      this.motionRequestGeneration += 1;
      this.avatarRequest = null;
      this.updateState({
        requestedAvatar: null,
        loading: false,
        error: null,
      });
      return Promise.resolve("applied");
    }

    if (this.avatarRequest?.id === id) {
      return this.avatarRequest.promise;
    }

    const generation = ++this.avatarGeneration;
    this.motionRequestGeneration += 1;
    this.updateState({
      requestedAvatar: id,
      loading: true,
      error: null,
    });

    const promise = this.performAvatarSwitch(id, generation).finally(() => {
      if (this.avatarRequest?.promise === promise) {
        this.avatarRequest = null;
      }
    });
    this.avatarRequest = { id, promise };
    return promise;
  }

  public requestMotion(
    id: MotionId,
    onFinished?: () => void,
  ): Promise<MotionPlaybackResult> {
    if (this.bundle === null || this.state.motion === null) {
      return Promise.resolve("superseded");
    }

    const avatarGeneration = this.avatarGeneration;
    const requestGeneration = ++this.motionRequestGeneration;
    if (this.bundle.unavailableMotions.has(id)) {
      return Promise.resolve("unavailable");
    }
    if (this.bundle.actions.has(id)) {
      return Promise.resolve(
        this.acceptMotion(id, onFinished, avatarGeneration, requestGeneration),
      );
    }

    return this.ensureAction(
      id,
      avatarGeneration,
      requestGeneration,
    ).then((action) => {
      if (action !== null) {
        return this.acceptMotion(
          id,
          onFinished,
          avatarGeneration,
          requestGeneration,
        );
      }
      if (
        this.disposed ||
        avatarGeneration !== this.avatarGeneration ||
        requestGeneration !== this.motionRequestGeneration
      ) {
        return "superseded";
      }
      return "unavailable";
    });
  }

  private acceptMotion(
    id: MotionId,
    onFinished: (() => void) | undefined,
    avatarGeneration: number,
    requestGeneration: number,
  ): MotionPlaybackResult {
    if (
      this.bundle === null ||
      this.state.motion === null ||
      avatarGeneration !== this.avatarGeneration ||
      requestGeneration !== this.motionRequestGeneration
    ) {
      return "superseded";
    }

    return this.acceptAvailableMotion(id, onFinished);
  }

  private acceptAvailableMotion(
    id: MotionId,
    onFinished?: () => void,
    onStarted?: () => void,
  ): MotionPlaybackResult {
    const bundle = this.bundle;
    if (bundle === null || this.state.motion === null) {
      return "superseded";
    }
    const loop = motionDefinition(id).loop;
    if (this.fade !== null) {
      if (id === this.fade.targetId) {
        this.pendingRequest = null;
        if (
          loop === "once" &&
          this.oneShot?.action === this.fade.target
        ) {
          this.playbackGeneration += 1;
          this.queuedReturn = null;
          this.oneShot = {
            action: this.oneShot.action,
            generation: this.playbackGeneration,
            returnTo: this.persistentMotion,
            onFinished,
          };
        }
      } else if (onStarted !== undefined && this.pendingRequest !== null) {
        this.pendingRequest = { ...this.pendingRequest, onStarted };
      } else if (id !== this.pendingRequest?.id) {
        this.pendingRequest = {
          id,
          onFinished,
          onStarted: this.pendingRequest?.onStarted ?? onStarted,
        };
      }
      return "started";
    }

    if (id === this.state.motion) {
      const action = bundle.actions.get(id);
      if (
        loop === "once" &&
        onFinished !== undefined &&
        action !== undefined &&
        this.oneShot?.action === action
      ) {
        this.playbackGeneration += 1;
        this.queuedReturn = null;
        this.oneShot = {
          action,
          generation: this.playbackGeneration,
          returnTo: this.persistentMotion,
          onFinished,
        };
      }
      onStarted?.();
      return "started";
    }

    this.playbackGeneration += 1;
    this.startTransition(id, onFinished);
    onStarted?.();
    return "started";
  }

  public update(delta: number): void {
    if (this.bundle === null) {
      return;
    }

    this.bundle.mixer.update(delta);
    this.options.applyBehavior?.(this.bundle.vrm, delta);
    this.bundle.vrm.update(delta);

    if (this.fade !== null) {
      this.fade.remaining -= delta;
      if (this.fade.remaining <= 0) {
        this.fade.source.stop();
        this.fade = null;
        const pending = this.pendingRequest;
        this.pendingRequest = null;
        if (pending !== null && pending.id !== this.state.motion) {
          this.playbackGeneration += 1;
          this.startTransition(pending.id, pending.onFinished);
          pending.onStarted?.();
        }
      }
    }

    const queuedReturn = this.queuedReturn;
    this.queuedReturn = null;
    if (
      queuedReturn !== null &&
      queuedReturn.generation === this.playbackGeneration &&
      this.oneShot?.generation === queuedReturn.generation
    ) {
      this.acceptAvailableMotion(
        queuedReturn.motion,
        undefined,
        queuedReturn.onFinished,
      );
    }
  }

  public resetSpringBones(): void {
    this.bundle?.vrm.springBoneManager?.reset();
  }

  public dispose(): void {
    if (this.disposed) {
      return;
    }

    this.disposed = true;
    this.avatarGeneration += 1;
    this.motionRequestGeneration += 1;
    this.avatarRequest = null;
    this.playbackGeneration += 1;
    this.fade = null;
    this.pendingRequest = null;
    this.oneShot = null;
    this.queuedReturn = null;

    const bundle = this.bundle;
    this.bundle = null;
    if (bundle !== null) {
      this.disposeBundle(bundle);
    }

    this.updateState({
      avatar: null,
      requestedAvatar: null,
      motion: null,
      loading: false,
      error: null,
    });
  }

  private async performAvatarSwitch(
    id: AvatarId,
    generation: number,
  ): Promise<AvatarSwitchResult> {
    let vrm: VRM | null = null;
    try {
      vrm = await this.options.assets.loadAvatar(id);
      if (generation !== this.avatarGeneration) {
        this.options.adapters.disposeVrm(vrm);
        return "superseded";
      }

      const idleAnimation = await this.options.assets.loadMotion(
        PERSISTENT_MOTION_ID,
      );
      if (generation !== this.avatarGeneration) {
        this.options.adapters.disposeVrm(vrm);
        return "superseded";
      }
      if (idleAnimation === null) {
        throw new Error(
          `Required bootstrap motion ${PERSISTENT_MOTION_ID} is unavailable`,
        );
      }

      const replacement = this.buildBundle(vrm, idleAnimation);
      vrm = null;
      try {
        this.options.preflightAvatar?.(replacement.vrm);
      } catch (error) {
        this.disposeBundle(replacement);
        throw error;
      }
      const previous = this.bundle;

      this.options.scene.add(replacement.vrm.scene);
      this.bundle = replacement;
      this.playbackGeneration += 1;
      this.fade = null;
      this.pendingRequest = null;
      this.persistentMotion = PERSISTENT_MOTION_ID;
      this.oneShot = null;
      this.queuedReturn = null;
      this.startPersistentPose(replacement);
      if (previous !== null) {
        this.disposeBundle(previous);
      }

      this.updateState({
        avatar: id,
        requestedAvatar: null,
        motion: PERSISTENT_MOTION_ID,
        loading: false,
        error: null,
      });
      return "applied";
    } catch (error) {
      if (vrm !== null) {
        this.options.adapters.disposeVrm(vrm);
      }
      if (generation !== this.avatarGeneration) {
        return "superseded";
      }
      this.updateState({
        requestedAvatar: null,
        loading: false,
        error: error instanceof Error ? error.message : "Unable to load avatar",
      });
      throw error;
    }
  }

  private buildBundle(vrm: VRM, idleAnimation: VRMAnimation): PlaybackBundle {
    this.options.adapters.prepareVrm(vrm);
    const mixer = this.options.adapters.createMixer(vrm.scene);
    const clips = new Map<MotionId, AnimationClip>();
    const actions = new Map<MotionId, AnimationAction>();
    const unavailableMotions = new Set<MotionId>();

    try {
      const clip = this.createValidatedClip(
        PERSISTENT_MOTION_ID,
        idleAnimation,
        vrm,
      );
      clips.set(PERSISTENT_MOTION_ID, clip);
      actions.set(PERSISTENT_MOTION_ID, mixer.clipAction(clip));
    } catch (error) {
      mixer.stopAllAction();
      for (const clip of clips.values()) {
        mixer.uncacheClip(clip);
      }
      mixer.uncacheRoot(vrm.scene);
      throw error;
    }
    const finishedListener = (event: { action: AnimationAction }): void => {
      const oneShot = this.oneShot;
      if (
        this.bundle?.mixer === mixer &&
        oneShot !== null &&
        event.action === oneShot.action &&
        oneShot.generation === this.playbackGeneration
      ) {
        this.queuedReturn = {
          generation: oneShot.generation,
          motion: oneShot.returnTo,
          onFinished: oneShot.onFinished,
        };
      }
    };
    mixer.addEventListener("finished", finishedListener);
    return { vrm, mixer, clips, actions, unavailableMotions, finishedListener };
  }

  private async ensureAction(
    id: MotionId,
    avatarGeneration: number,
    requestGeneration: number,
  ): Promise<AnimationAction | null> {
    const bundle = this.bundle;
    if (
      bundle === null ||
      avatarGeneration !== this.avatarGeneration ||
      requestGeneration !== this.motionRequestGeneration
    ) {
      return null;
    }

    const existing = bundle.actions.get(id);
    if (existing !== undefined) {
      return existing;
    }
    if (bundle.unavailableMotions.has(id)) {
      return null;
    }

    const animation = await this.options.assets.loadMotion(id);
    if (
      animation === null ||
      this.disposed ||
      avatarGeneration !== this.avatarGeneration ||
      requestGeneration !== this.motionRequestGeneration ||
      this.bundle !== bundle
    ) {
      return null;
    }

    const actionAfterLoad = bundle.actions.get(id);
    if (actionAfterLoad !== undefined) {
      return actionAfterLoad;
    }

    let clip: AnimationClip | null = null;
    try {
      clip = this.createValidatedClip(id, animation, bundle.vrm);
      const action = bundle.mixer.clipAction(clip);
      bundle.clips.set(id, clip);
      bundle.actions.set(id, action);
      return action;
    } catch {
      if (clip !== null) {
        bundle.mixer.uncacheClip(clip);
      }
      if (
        !this.disposed &&
        avatarGeneration === this.avatarGeneration &&
        requestGeneration === this.motionRequestGeneration &&
        this.bundle === bundle
      ) {
        bundle.unavailableMotions.add(id);
      }
      return null;
    }
  }

  private createValidatedClip(
    id: MotionId,
    animation: VRMAnimation,
    vrm: VRM,
  ): AnimationClip {
    const clip = this.options.adapters.createClip(id, animation, vrm);
    if (
      !Number.isFinite(clip.duration) ||
      clip.duration <= 0 ||
      clip.tracks.length === 0
    ) {
      throw new Error(`Motion ${id} produced an empty animation clip`);
    }
    clip.name = id;
    return clip;
  }

  private startPersistentPose(bundle: PlaybackBundle): void {
    const pose = bundle.actions.get(PERSISTENT_MOTION_ID);
    if (pose === undefined) {
      throw new Error(`Missing action: ${PERSISTENT_MOTION_ID}`);
    }

    const loop = motionDefinition(PERSISTENT_MOTION_ID).loop;
    pose
      .reset()
      .setLoop(
        loop === "repeat" ? LoopRepeat : LoopOnce,
        loop === "repeat" ? Number.POSITIVE_INFINITY : 1,
      )
      .setEffectiveTimeScale(1)
      .setEffectiveWeight(1);
    pose.clampWhenFinished = loop === "once";
    pose.play();
  }

  private startTransition(id: MotionId, onFinished?: () => void): void {
    if (this.bundle === null || this.state.motion === null) {
      return;
    }

    const source = this.bundle.actions.get(this.state.motion);
    const target = this.bundle.actions.get(id);
    if (source === undefined || target === undefined) {
      throw new Error(`Missing action for transition to ${id}`);
    }

    const loop = motionDefinition(id).loop;
    target
      .reset()
      .setLoop(
        loop === "repeat" ? LoopRepeat : LoopOnce,
        loop === "repeat" ? Number.POSITIVE_INFINITY : 1,
      )
      .setEffectiveTimeScale(1)
      .setEffectiveWeight(1);
    target.clampWhenFinished = loop === "once";
    target.play();
    const fadeDuration = this.fadeDuration(this.state.motion, id);
    source.crossFadeTo(target, fadeDuration, false);

    if (loop === "repeat") {
      this.persistentMotion = id;
      this.oneShot = null;
    } else {
      this.oneShot = {
        action: target,
        generation: this.playbackGeneration,
        returnTo: this.persistentMotion,
        onFinished,
      };
    }
    this.fade = {
      source,
      target,
      targetId: id,
      remaining: fadeDuration,
    };
    this.updateState({ motion: id });
    this.options.onTransitionStarted?.(id);
  }

  private fadeDuration(source: MotionId, target: MotionId): number {
    return Math.max(
      motionDefinition(source).fadeOutMilliseconds,
      motionDefinition(target).fadeInMilliseconds,
    ) / 1_000;
  }

  private disposeBundle(bundle: PlaybackBundle): void {
    bundle.mixer.removeEventListener("finished", bundle.finishedListener);
    bundle.mixer.stopAllAction();
    for (const clip of bundle.clips.values()) {
      bundle.mixer.uncacheClip(clip);
    }
    bundle.mixer.uncacheRoot(bundle.vrm.scene);
    this.options.scene.remove(bundle.vrm.scene);
    this.options.adapters.disposeVrm(bundle.vrm);
  }

  private updateState(changes: Partial<ControllerSnapshot>): void {
    this.state = { ...this.state, ...changes };
    this.options.onStateChange?.(this.snapshot);
  }
}
