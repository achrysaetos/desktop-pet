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
  MOTIONS,
  PERSISTENT_MOTION_ID,
  isLoopingMotion,
  loopSeamMetadata,
  type LoopSeamMetadata,
  type AvatarId,
  type MotionId,
} from "./catalog";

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
  onStateChange?: (snapshot: ControllerSnapshot) => void;
  onAvatarCommitted?: (vrm: VRM) => void;
  onProceduralUpdate?: (vrm: VRM, delta: number) => void;
  onOneShotCompleted?: (id: MotionId) => void;
}

interface PlaybackBundle {
  vrm: VRM;
  mixer: AnimationMixer;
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
  targetId: MotionId;
  remaining: number;
}

interface ActiveOneShot {
  id: MotionId;
  action: AnimationAction;
  generation: number;
  returnTo: MotionId;
}

interface QueuedReturn {
  generation: number;
  motion: MotionId;
}

const FADE_DURATION = 0.25;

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
  private pendingMotion: MotionId | null = null;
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

  public requestMotion(id: MotionId): void {
    if (this.bundle === null || this.state.motion === null) {
      return;
    }

    if (this.fade !== null) {
      if (id === this.fade.targetId) {
        this.pendingMotion = null;
      } else if (id !== this.pendingMotion) {
        this.pendingMotion = id;
      }
      return;
    }

    if (id === this.state.motion) {
      return;
    }

    this.playbackGeneration += 1;
    this.startTransition(id);
  }

  public replaceMotion(id: MotionId): void {
    if (this.bundle === null || this.state.motion === null) {
      return;
    }

    if (this.fade !== null) {
      this.fade.source.stop();
      this.fade = null;
    }
    this.pendingMotion = null;
    this.queuedReturn = null;
    this.playbackGeneration += 1;

    if (id !== this.state.motion) {
      this.startTransition(id);
      return;
    }

    const { action, looping } = this.prepareAction(id);
    this.recordActiveMotion(id, action, looping);
    this.updateState({ motion: id });
  }

  public update(delta: number): void {
    if (this.bundle === null) {
      return;
    }

    this.bundle.mixer.update(delta);
    this.options.onProceduralUpdate?.(this.bundle.vrm, delta);
    this.bundle.vrm.update(delta);

    if (this.fade !== null) {
      this.fade.remaining -= delta;
      if (this.fade.remaining <= 0) {
        this.fade.source.stop();
        this.fade = null;
        const pending = this.pendingMotion;
        this.pendingMotion = null;
        if (pending !== null && pending !== this.state.motion) {
          this.playbackGeneration += 1;
          this.startTransition(pending);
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
      this.requestMotion(queuedReturn.motion);
    }
  }

  public dispose(): void {
    if (this.disposed) {
      return;
    }

    this.disposed = true;
    this.avatarGeneration += 1;
    this.avatarRequest = null;
    this.playbackGeneration += 1;
    this.fade = null;
    this.pendingMotion = null;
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

      this.options.adapters.prepareVrm(vrm);
      const replacement = this.buildBundle(vrm);
      vrm = null;
      const previous = this.bundle;

      this.options.scene.add(replacement.vrm.scene);
      this.bundle = replacement;
      this.playbackGeneration += 1;
      this.fade = null;
      this.pendingMotion = null;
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
      this.options.onAvatarCommitted?.(replacement.vrm);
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

    const mixer = this.options.adapters.createMixer(vrm.scene);
    const actions = new Map<MotionId, AnimationAction>();

    for (const { id } of MOTIONS) {
      const animation = this.motions.get(id);
      if (animation === undefined) {
        throw new Error(`Missing cached motion: ${id}`);
      }

      const clip = this.options.adapters.createClip(id, animation, vrm);
      if (
        !Number.isFinite(clip.duration) ||
        clip.duration <= 0 ||
        clip.tracks.length === 0
      ) {
        throw new Error(`Motion ${id} produced an empty animation clip`);
      }
      const seam = loopSeamMetadata(id);
      if (seam !== null && !hasContinuousLoopSeam(clip, seam)) {
        throw new Error(`${id} loop seam exceeds its catalog tolerance`);
      }

      clip.name = id;
      actions.set(id, mixer.clipAction(clip));
    }

    vrm.scene.traverse((object) => {
      object.frustumCulled = false;
    });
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
        };
        this.options.onOneShotCompleted?.(oneShot.id);
      }
    };
    mixer.addEventListener("finished", finishedListener);
    return { vrm, mixer, actions, finishedListener };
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

  private startTransition(id: MotionId): void {
    if (this.bundle === null || this.state.motion === null) {
      return;
    }

    const source = this.bundle.actions.get(this.state.motion);
    const target = this.bundle.actions.get(id);
    if (source === undefined || target === undefined) {
      throw new Error(`Missing action for transition to ${id}`);
    }

    const prepared = this.prepareAction(id);
    const looping = prepared.looping;
    source.crossFadeTo(target, FADE_DURATION, false);

    this.recordActiveMotion(id, target, looping);
    this.fade = {
      source,
      target,
      targetId: id,
      remaining: FADE_DURATION,
    };
    this.updateState({ motion: id });
  }

  private prepareAction(id: MotionId): {
    action: AnimationAction;
    looping: boolean;
  } {
    const action = this.bundle?.actions.get(id);
    if (action === undefined) {
      throw new Error(`Missing action: ${id}`);
    }
    const looping = isLoopingMotion(id);
    action
      .reset()
      .setLoop(
        looping ? LoopRepeat : LoopOnce,
        looping ? Number.POSITIVE_INFINITY : 1,
      )
      .setEffectiveTimeScale(1)
      .setEffectiveWeight(1);
    action.clampWhenFinished = !looping;
    action.play();
    return { action, looping };
  }

  private recordActiveMotion(
    id: MotionId,
    action: AnimationAction,
    looping: boolean,
  ): void {
    if (looping) {
      this.persistentMotion = id;
      this.oneShot = null;
    } else {
      this.oneShot = {
        id,
        action,
        generation: this.playbackGeneration,
        returnTo: this.persistentMotion,
      };
    }
  }

  private disposeBundle(bundle: PlaybackBundle): void {
    bundle.mixer.removeEventListener("finished", bundle.finishedListener);
    bundle.mixer.stopAllAction();
    bundle.mixer.uncacheRoot(bundle.vrm.scene);
    this.options.scene.remove(bundle.vrm.scene);
    this.options.adapters.disposeVrm(bundle.vrm);
  }

  private updateState(changes: Partial<ControllerSnapshot>): void {
    this.state = { ...this.state, ...changes };
    this.options.onStateChange?.(this.snapshot);
  }
}

function hasContinuousLoopSeam(
  clip: AnimationClip,
  tolerance: LoopSeamMetadata,
): boolean {
  return clip.tracks.every((track) => {
    const valueSize = track.getValueSize();
    const keyframeCount = track.times.length;
    if (keyframeCount === 0 || valueSize <= 0) {
      return false;
    }
    const lastOffset = (keyframeCount - 1) * valueSize;
    if (track.name.includes(".position")) {
      let squaredDistance = 0;
      for (let index = 0; index < valueSize; index += 1) {
        const first = track.values[index];
        const last = track.values[lastOffset + index];
        if (first === undefined || last === undefined) {
          return false;
        }
        const delta = last - first;
        squaredDistance += delta * delta;
      }
      return Math.sqrt(squaredDistance) <= tolerance.maximumPositionDelta;
    }
    if (track.name.includes(".quaternion")) {
      if (valueSize !== 4) {
        return false;
      }
      let dot = 0;
      let firstNorm = 0;
      let lastNorm = 0;
      for (let index = 0; index < valueSize; index += 1) {
        const first = track.values[index];
        const last = track.values[lastOffset + index];
        if (first === undefined || last === undefined) {
          return false;
        }
        dot += first * last;
        firstNorm += first * first;
        lastNorm += last * last;
      }
      if (firstNorm === 0 || lastNorm === 0) {
        return false;
      }
      const cosine = Math.min(
        1,
        Math.abs(dot) / Math.sqrt(firstNorm * lastNorm),
      );
      return (
        2 * Math.acos(cosine) <= tolerance.maximumRotationRadians
      );
    }
    return true;
  });
}
