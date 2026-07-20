import { AmbientScheduler } from "./ambientScheduler";
import { AnimationController } from "./animationController";
import { AssetRepository, createAssetLoader } from "./assetRepository";
import { BehaviorDirector } from "./behaviorDirector";
import {
  ProductionCharacterRuntime,
  type NativeNotifier,
} from "./characterRuntime";
import { CharacterRenderer } from "./characterRenderer";
import { PRODUCTION_MOTIONS } from "./catalog";
import { THREE_VRM_PLAYBACK } from "./threeVrmPlayback";
import {
  VrmBehaviorApplicator,
  type BehaviorMotionPort,
} from "./vrmBehaviorApplicator";

export function createProductionCharacterRuntime(
  container: HTMLElement,
  baseUrl: string,
  nativeNotify: NativeNotifier,
): ProductionCharacterRuntime {
  const renderer = new CharacterRenderer(container);
  const repository = new AssetRepository(
    createAssetLoader(),
    baseUrl,
    PRODUCTION_MOTIONS,
  );
  let controller: AnimationController;
  const motionPort: BehaviorMotionPort = {
    requestMotion: (id) => controller.requestPersistentMotion(id),
    playReaction: (id, generation, lifecycle) => {
      controller.requestOneShot(id, generation, ({ phase }) => {
        lifecycle(phase);
      });
    },
    cancelReaction: (generation) => controller.cancelOneShot(generation),
  };
  const applicator = new VrmBehaviorApplicator(motionPort);
  const monotonicClock = { nowMilliseconds: () => performance.now() };
  const ambient = new AmbientScheduler(
    monotonicClock,
    Math.random,
  );
  let runtime: ProductionCharacterRuntime | null = null;
  const director = new BehaviorDirector(
    applicator,
    (sequence) => {
      nativeNotify("reactionCompleted", sequence.toString());
    },
    (category) => ambient.noteAttentionCategory(category),
    monotonicClock,
  );
  controller = new AnimationController({
    scene: renderer.scene,
    assets: repository,
    adapters: THREE_VRM_PLAYBACK,
    motionDefinitions: PRODUCTION_MOTIONS,
    applyBehavior: (vrm, delta) => applicator.applyTo(vrm, delta),
    preflightAvatar: (vrm) => renderer.frameAvatar(vrm),
    onTransitionStarted: () => runtime?.noteAnimationTransition(),
  });

  runtime = new ProductionCharacterRuntime({
    ambient,
    director,
    nativeNotify,
    page: document,
    playback: controller,
    view: renderer,
    frameClock: monotonicClock,
  });
  return runtime;
}
