import { AmbientScheduler } from "./ambientScheduler";
import { AnimationController } from "./animationController";
import { AttentionController } from "./attentionController";
import { AssetRepository, createAssetLoader } from "./assetRepository";
import { BEHAVIOR_DEFINITIONS } from "./behaviorDefinitions";
import { BehaviorDirector, type BehaviorClock } from "./behaviorDirector";
import {
  ProductionCharacterRuntime,
  type NativeNotifier,
} from "./characterRuntime";
import { CharacterRenderer } from "./characterRenderer";
import { DecisionTrace } from "./decisionTrace";
import { SeededBehaviorRandom } from "./seededRandom";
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
  const repository = new AssetRepository(createAssetLoader(), baseUrl);
  const clock: BehaviorClock = { nowMilliseconds: () => performance.now() };
  const random = new SeededBehaviorRandom();
  const attention = new AttentionController();
  const trace = import.meta.env.DEV ? new DecisionTrace() : undefined;
  let controller: AnimationController;
  const motionPort: BehaviorMotionPort = {
    requestMotion: (id, completion) => controller.requestMotion(id, completion),
    cancelFullBody: (_generation) => undefined,
  };
  const applicator = new VrmBehaviorApplicator(motionPort);
  const ambient = new AmbientScheduler(clock, Math.random);
  let runtime: ProductionCharacterRuntime | null = null;

  controller = new AnimationController({
    scene: renderer.scene,
    assets: repository,
    adapters: THREE_VRM_PLAYBACK,
    applyBehavior: (vrm) => applicator.applyTo(vrm),
    preflightAvatar: (vrm) => renderer.frameAvatar(vrm),
    onTransitionStarted: () => runtime?.noteAnimationTransition(),
  });
  const director = new BehaviorDirector(
    applicator,
    attention,
    {
      clock,
      random,
      definitions: BEHAVIOR_DEFINITIONS,
      isMotionAvailable: (id) => repository.motionStatus(id) !== "unavailable",
      trace,
    },
    (sequence) => nativeNotify("reactionCompleted", sequence.toString()),
  );

  runtime = new ProductionCharacterRuntime({
    ambient,
    director,
    nativeNotify,
    page: document,
    playback: controller,
    view: renderer,
  });
  return runtime;
}
