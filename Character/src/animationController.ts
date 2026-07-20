import type {
  AnimationAction,
  AnimationClip,
  AnimationMixer,
  Object3D,
  Scene,
} from "three";
import type { VRM } from "@pixiv/three-vrm";
import type { VRMAnimation } from "@pixiv/three-vrm-animation";

import { LoopOnce, LoopRepeat } from "three";

import {
  PERSISTENT_MOTION_ID,
  type AvatarId,
  type MotionDefinition,
  type MotionId,
} from "./catalog";
import {
  BehaviorTuning,
  type PlaybackTuning,
} from "./behaviorTuning";

export type AvatarSwitchResult = "applied" | "superseded";

export interface AnimationAssets {
  loadMotions(): Promise<ReadonlyMap<MotionId, VRMAnimation>>;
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
  motionDefinitions: readonly MotionDefinition[];
  onStateChange?: (snapshot: ControllerSnapshot) => void;
  preflightAvatar?: (vrm: VRM) => void;
  onTransitionStarted?: (motion: MotionId) => void;
  applyBehavior?: (vrm: VRM, delta: number) => void;
  playbackTuning?: PlaybackTuning;
}

export type OneShotLifecyclePhase = "started" | "finished" | "cancelled";

export interface OneShotLifecycleEvent {
  generation: number;
  phase: OneShotLifecyclePhase;
}

export type OneShotLifecycleListener = (
  event: OneShotLifecycleEvent,
) => void;

interface PlaybackBundle {
  vrm: VRM;
  mixer: AnimationMixer;
  clips: ReadonlyMap<MotionId, AnimationClip>;
  actions: ReadonlyMap<MotionId, AnimationAction>;
  finishedListener: (event: { action: AnimationAction }) => void;
}

interface AvatarRequest {
  id: AvatarId;
  promise: Promise<AvatarSwitchResult>;
}

interface ActiveFade {
  source: AnimationAction;
  target: AnimationAction;
  remaining: number;
}

interface ActiveOneShot {
  id: MotionId;
  action: AnimationAction;
  generation: number;
  playbackGeneration: number;
  returnTo: MotionId;
  notify: OneShotLifecycleListener;
  terminal: boolean;
}

interface QueuedReturn {
  playbackGeneration: number;
}

interface OneShotRequest {
  id: MotionId;
  generation: number;
  notify: OneShotLifecycleListener;
  terminal: boolean;
}

export class AnimationController {
  private state: ControllerSnapshot = {
    avatar: null,
    requestedAvatar: null,
    motion: null,
    loading: false,
    error: null,
  };
  private motions: ReadonlyMap<MotionId, VRMAnimation> | null = null;
  private bundle: PlaybackBundle | null = null;
  private avatarGeneration = 0;
  private avatarRequest: AvatarRequest | null = null;
  private fade: ActiveFade | null = null;
  private pendingOneShot: OneShotRequest | null = null;
  private playbackGeneration = 0;
  private persistentMotion: MotionId = PERSISTENT_MOTION_ID;
  private oneShot: ActiveOneShot | null = null;
  private queuedReturn: QueuedReturn | null = null;
  private highestOneShotGeneration: number | null = null;
  private oneShotCancellationFloor: number | null = null;
  private acceptsOneShotRequests = true;
  private reducedMotion = false;
  private disposed = false;
  private readonly playbackTuning: PlaybackTuning;

  public constructor(private readonly options: AnimationControllerOptions) {
    this.playbackTuning = options.playbackTuning ?? BehaviorTuning.playback;
  }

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
      this.motions = await this.options.assets.loadMotions();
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
    if (this.motions === null) {
      return Promise.reject(
        new Error("AnimationController must be initialized first"),
      );
    }

    if (this.state.avatar === id && this.bundle !== null) {
      this.avatarGeneration += 1;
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

  public requestPersistentMotion(id: MotionId): void {
    const definition = this.motionDefinition(id);
    if (definition?.role !== "idle" || definition.loop !== "repeat") {
      return;
    }

    this.persistentMotion = id;
    if (this.reducedMotion) {
      return;
    }
    if (this.oneShot !== null) {
      this.oneShot.returnTo = id;
      return;
    }
    if (this.pendingOneShot !== null) {
      return;
    }
    if (
      this.bundle === null ||
      this.state.motion === null ||
      id === this.state.motion
    ) {
      return;
    }

    this.playbackGeneration += 1;
    this.startPersistentTransition(id);
  }

  public requestOneShot(
    id: MotionId,
    generation: number,
    notify: OneShotLifecycleListener,
  ): void {
    const request: OneShotRequest = {
      id,
      generation,
      notify,
      terminal: false,
    };
    if (
      this.highestOneShotGeneration !== null &&
      generation <= this.highestOneShotGeneration
    ) {
      return;
    }
    this.highestOneShotGeneration = generation;
    if (
      this.oneShotCancellationFloor !== null &&
      generation <= this.oneShotCancellationFloor
    ) {
      this.cancelRequest(request);
      return;
    }
    if (
      this.disposed ||
      this.reducedMotion ||
      !this.acceptsOneShotRequests ||
      this.bundle === null ||
      this.state.motion === null ||
      !this.isOneShot(id)
    ) {
      this.cancelRequest(request);
      return;
    }

    if (this.state.motion === id) {
      this.cancelOutstandingOneShots();
      this.playbackGeneration += 1;
      this.cancelRequest(request);
      this.returnToPersistentMotion();
      return;
    }

    this.cancelOutstandingOneShots();

    if (this.fade !== null) {
      this.pendingOneShot = request;
      return;
    }

    this.startOneShot(request);
  }

  public cancelOneShot(generation: number): void {
    this.oneShotCancellationFloor = Math.max(
      this.oneShotCancellationFloor ?? generation,
      generation,
    );
    let cancelled = false;
    if (
      this.pendingOneShot !== null &&
      this.pendingOneShot.generation <= generation
    ) {
      const pending = this.pendingOneShot;
      this.pendingOneShot = null;
      this.cancelRequest(pending);
      cancelled = true;
    }
    if (this.oneShot !== null && this.oneShot.generation <= generation) {
      const active = this.oneShot;
      this.oneShot = null;
      this.queuedReturn = null;
      this.playbackGeneration += 1;
      this.cancelRequest(active);
      cancelled = true;
    }

    if (cancelled) {
      this.returnToPersistentMotion();
    }
  }

  public setReducedMotion(reducedMotion: boolean): void {
    if (this.disposed || reducedMotion === this.reducedMotion) {
      return;
    }
    this.reducedMotion = reducedMotion;
    const bundle = this.bundle;
    if (bundle === null) {
      return;
    }

    this.playbackGeneration += 1;
    this.fade = null;
    this.queuedReturn = null;
    if (reducedMotion) {
      this.cancelOutstandingOneShots();
      bundle.mixer.stopAllAction();
      bundle.vrm.humanoid.resetNormalizedPose();
      this.updateState({ motion: null });
      return;
    }

    this.persistentMotion = PERSISTENT_MOTION_ID;
    this.startPersistentPose(bundle);
    this.updateState({ motion: PERSISTENT_MOTION_ID });
  }

  public update(delta: number): void {
    if (this.bundle === null) {
      return;
    }

    if (!this.reducedMotion) {
      this.bundle.mixer.update(delta);
    }
    this.options.applyBehavior?.(this.bundle.vrm, delta);
    this.bundle.vrm.update(delta);

    if (this.fade !== null) {
      this.fade.remaining -= delta;
      if (this.fade.remaining <= 0) {
        this.fade.source.stop();
        this.fade = null;
        const pending = this.pendingOneShot;
        this.pendingOneShot = null;
        if (pending !== null) {
          this.startOneShot(pending);
        }
      }
    }

    const queuedReturn = this.queuedReturn;
    this.queuedReturn = null;
    if (
      queuedReturn !== null &&
      queuedReturn.playbackGeneration === this.playbackGeneration &&
      this.oneShot?.playbackGeneration === queuedReturn.playbackGeneration
    ) {
      this.finishOneShot(this.oneShot);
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
    this.avatarRequest = null;
    this.cancelOutstandingOneShots();
    this.playbackGeneration += 1;
    this.fade = null;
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

      const replacement = this.buildBundle(vrm);
      vrm = null;
      try {
        this.options.preflightAvatar?.(replacement.vrm);
      } catch (error) {
        this.disposeBundle(replacement);
        throw error;
      }
      const previous = this.bundle;

      this.acceptsOneShotRequests = false;
      try {
        this.options.scene.add(replacement.vrm.scene);
        this.cancelOutstandingOneShots();
        this.bundle = replacement;
        this.playbackGeneration += 1;
        this.fade = null;
        this.persistentMotion = PERSISTENT_MOTION_ID;
        this.queuedReturn = null;
        if (this.reducedMotion) {
          replacement.mixer.stopAllAction();
          replacement.vrm.humanoid.resetNormalizedPose();
        } else {
          this.startPersistentPose(replacement);
        }
        if (previous !== null) {
          this.disposeBundle(previous);
        }

        this.updateState({
          avatar: id,
          requestedAvatar: null,
          motion: this.reducedMotion ? null : PERSISTENT_MOTION_ID,
          loading: false,
          error: null,
        });
      } finally {
        this.acceptsOneShotRequests = !this.disposed;
      }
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

  private buildBundle(vrm: VRM): PlaybackBundle {
    if (this.motions === null) {
      throw new Error("Cached motions are unavailable");
    }

    this.options.adapters.prepareVrm(vrm);
    const mixer = this.options.adapters.createMixer(vrm.scene);
    const clips = new Map<MotionId, AnimationClip>();
    const actions = new Map<MotionId, AnimationAction>();

    try {
      for (const { id } of this.options.motionDefinitions) {
        const motionId = id as MotionId;
        const animation = this.motions.get(motionId);
        if (animation === undefined) {
          throw new Error(`Missing cached motion: ${id}`);
        }

        const clip = this.options.adapters.createClip(motionId, animation, vrm);
        if (
          !Number.isFinite(clip.duration) ||
          clip.duration <= 0 ||
          clip.tracks.length === 0
        ) {
          throw new Error(`Motion ${id} produced an empty animation clip`);
        }

        clip.name = id;
        clips.set(motionId, clip);
        actions.set(motionId, mixer.clipAction(clip));
      }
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
        oneShot.playbackGeneration === this.playbackGeneration &&
        this.queuedReturn === null
      ) {
        this.queuedReturn = {
          playbackGeneration: oneShot.playbackGeneration,
        };
      }
    };
    mixer.addEventListener("finished", finishedListener);
    return { vrm, mixer, clips, actions, finishedListener };
  }

  private startPersistentPose(bundle: PlaybackBundle): void {
    const pose = bundle.actions.get(PERSISTENT_MOTION_ID);
    if (pose === undefined) {
      throw new Error(`Missing action: ${PERSISTENT_MOTION_ID}`);
    }

    pose
      .reset()
      .setLoop(LoopRepeat, Number.POSITIVE_INFINITY)
      .setEffectiveTimeScale(1)
      .setEffectiveWeight(1);
    pose.clampWhenFinished = false;
    pose.play();
  }

  private startPersistentTransition(id: MotionId): void {
    const target = this.startTransition(id, "persistent");
    if (target === null) {
      return;
    }

    this.persistentMotion = id;
  }

  private startOneShot(request: OneShotRequest): void {
    if (this.bundle === null || this.state.motion === null) {
      this.cancelRequest(request);
      return;
    }

    this.playbackGeneration += 1;
    const playbackGeneration = this.playbackGeneration;
    const action = this.startTransition(request.id, "oneShot");
    if (action === null) {
      this.cancelRequest(request);
      return;
    }

    this.oneShot = {
      ...request,
      action,
      playbackGeneration,
      returnTo: this.persistentMotion,
    };
    this.notify(request, "started");
  }

  private startTransition(
    id: MotionId,
    role: "persistent" | "oneShot",
  ): AnimationAction | null {
    if (this.bundle === null || this.state.motion === null) {
      return null;
    }

    const source = this.bundle.actions.get(this.state.motion);
    const target = this.bundle.actions.get(id);
    if (source === undefined || target === undefined) {
      throw new Error(`Missing action for transition to ${id}`);
    }

    target
      .reset()
      .setLoop(
        role === "persistent" ? LoopRepeat : LoopOnce,
        role === "persistent" ? Number.POSITIVE_INFINITY : 1,
      )
      .setEffectiveTimeScale(1)
      .setEffectiveWeight(1);
    target.clampWhenFinished = role === "oneShot";
    target.play();
    const crossfadeSeconds = this.playbackTuning.crossfadeMilliseconds / 1_000;
    source.crossFadeTo(target, crossfadeSeconds, false);

    this.fade = {
      source,
      target,
      remaining: crossfadeSeconds,
    };
    this.updateState({ motion: id });
    this.options.onTransitionStarted?.(id);
    return target;
  }

  private finishOneShot(oneShot: ActiveOneShot): void {
    if (this.oneShot !== oneShot) {
      return;
    }

    this.oneShot = null;
    this.queuedReturn = null;
    this.playbackGeneration += 1;
    this.startPersistentTransition(oneShot.returnTo);
    this.notify(oneShot, "finished");
  }

  private returnToPersistentMotion(): void {
    if (
      this.bundle === null ||
      this.state.motion === null ||
      this.state.motion === this.persistentMotion
    ) {
      return;
    }

    this.playbackGeneration += 1;
    this.startPersistentTransition(this.persistentMotion);
  }

  private cancelOutstandingOneShots(): void {
    const wasAcceptingRequests = this.acceptsOneShotRequests;
    this.acceptsOneShotRequests = false;
    try {
      if (this.pendingOneShot !== null) {
        const pending = this.pendingOneShot;
        this.pendingOneShot = null;
        this.cancelRequest(pending);
      }
      if (this.oneShot !== null) {
        const active = this.oneShot;
        this.oneShot = null;
        this.cancelRequest(active);
      }
      this.queuedReturn = null;
    } finally {
      this.acceptsOneShotRequests = wasAcceptingRequests && !this.disposed;
    }
  }

  private cancelRequest(request: OneShotRequest): void {
    if (request.terminal) {
      return;
    }
    request.terminal = true;
    this.deliverLifecycle(request, "cancelled");
  }

  private notify(
    request: OneShotRequest,
    phase: Exclude<OneShotLifecyclePhase, "cancelled">,
  ): void {
    if (request.terminal) {
      return;
    }
    if (phase === "finished") {
      request.terminal = true;
    }
    this.deliverLifecycle(request, phase);
  }

  private deliverLifecycle(
    request: OneShotRequest,
    phase: OneShotLifecyclePhase,
  ): void {
    try {
      request.notify({ generation: request.generation, phase });
    } catch {
      // Lifecycle observers must not compromise mixer/resource ownership.
    }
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

  private motionDefinition(id: MotionId): MotionDefinition | undefined {
    return this.options.motionDefinitions.find((definition) => definition.id === id);
  }

  private isOneShot(id: MotionId): boolean {
    const definition = this.motionDefinition(id);
    return definition !== undefined &&
      definition.role !== "idle" &&
      definition.loop === "once";
  }

  private updateState(changes: Partial<ControllerSnapshot>): void {
    this.state = { ...this.state, ...changes };
    this.options.onStateChange?.(this.snapshot);
  }
}
