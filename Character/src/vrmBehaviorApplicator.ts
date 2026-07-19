import { Vector3 } from "three";
import type { VRM } from "@pixiv/three-vrm";

import type { PhysiologyFrame } from "./ambientScheduler";
import type { MotionPlaybackResult } from "./animationController";
import type { ResolvedAttention } from "./attentionController";
import type {
  BehaviorPresentation,
  BehaviorSink,
} from "./behaviorDirector";
import type { MotionId } from "./motionManifest";

export interface BehaviorMotionPort {
  requestMotion(
    id: MotionId,
    onFinished?: () => void,
  ): Promise<MotionPlaybackResult>;
  cancelFullBody(generation: number): void;
}

const DEFAULT_ATTENTION: ResolvedAttention = {
  target: "ambient",
  point: null,
  stableDuringPerform: false,
  blinkRequested: false,
};

const DEFAULT_PRESENTATION: BehaviorPresentation = {
  motion: "standing_idle",
  expression: "neutral",
  expressionWeight: 1,
  attention: DEFAULT_ATTENTION,
  speaking: false,
};

const DEFAULT_PHYSIOLOGY: PhysiologyFrame = {
  blinkWeight: 0,
  vowelWeight: 0,
};

export class VrmBehaviorApplicator implements BehaviorSink {
  private presentation = DEFAULT_PRESENTATION;
  private physiology = DEFAULT_PHYSIOLOGY;
  private physiologyAttention = DEFAULT_ATTENTION;
  private blinkRequested = false;
  private activeGeneration: number | null = null;
  private minimumGeneration = 0;

  public constructor(private readonly motionPort: BehaviorMotionPort) {}

  public applyPresentation(presentation: BehaviorPresentation): void {
    this.presentation = copyPresentation(presentation);
    this.blinkRequested ||= presentation.attention.blinkRequested;
    void this.motionPort.requestMotion(presentation.motion).catch(() => undefined);
  }

  public applyPhysiology(
    frame: PhysiologyFrame,
    attention: ResolvedAttention,
  ): void {
    this.physiology = { ...frame };
    this.physiologyAttention = copyAttention(attention);
    this.blinkRequested ||= attention.blinkRequested;
  }

  public playFullBody(
    request: { motion: MotionId; generation: number },
    completion: (result: "finished" | "unavailable") => void,
  ): void {
    if (request.generation < this.minimumGeneration) {
      return;
    }
    const generation = request.generation;
    this.activeGeneration = generation;
    const onFinished = (): void => {
      if (this.activeGeneration !== generation || generation < this.minimumGeneration) {
        return;
      }
      this.activeGeneration = null;
      completion("finished");
    };
    const settleUnavailable = (): void => {
      if (this.activeGeneration !== generation || generation < this.minimumGeneration) {
        return;
      }
      this.activeGeneration = null;
      completion("unavailable");
    };
    void this.motionPort.requestMotion(request.motion, onFinished).then((result) => {
      if (this.activeGeneration !== generation || generation < this.minimumGeneration) {
        return;
      }
      if (result === "unavailable") {
        settleUnavailable();
      } else if (result === "superseded") {
        this.activeGeneration = null;
      }
    }, settleUnavailable);
  }

  public cancelFullBody(generation: number): void {
    this.minimumGeneration = Math.max(this.minimumGeneration, generation);
    this.activeGeneration = null;
    this.motionPort.cancelFullBody(generation);
  }

  public applyTo(vrm: VRM): void {
    const expressions = vrm.expressionManager;
    if (expressions !== undefined) {
      expressions.resetValues();
      applyStateExpression(expressions, this.presentation);
      expressions.setValue(
        "blink",
        this.blinkRequested
          ? 1
          : this.physiology.blinkWeight,
      );
      expressions.setValue(
        "aa",
        this.presentation.speaking ? this.physiology.vowelWeight : 0,
      );
      this.blinkRequested = false;
    }

    const lookAt = vrm.lookAt;
    if (lookAt === undefined) {
      return;
    }
    lookAt.autoUpdate = false;
    const target = this.presentation.attention.stableDuringPerform
      ? this.presentation.attention.point
      : this.physiologyAttention.point ?? this.presentation.attention.point;
    if (target === null) {
      lookAt.reset();
      return;
    }
    const worldTarget = new Vector3(
      (target.x - 0.5) * 2,
      1.4 + (0.5 - target.y) * 1.5,
      2.5,
    );
    vrm.scene.localToWorld(worldTarget);
    lookAt.lookAt(worldTarget);
  }
}

interface ExpressionWriter {
  setValue(name: string, weight: number): void;
}

function applyStateExpression(
  expressions: ExpressionWriter,
  presentation: BehaviorPresentation,
): void {
  switch (presentation.expression) {
    case "happy":
      expressions.setValue("happy", presentation.expressionWeight);
      break;
    case "sad":
      expressions.setValue("sad", presentation.expressionWeight);
      break;
    case "surprised":
      expressions.setValue("surprised", presentation.expressionWeight);
      break;
    case "subdued":
      expressions.setValue("relaxed", 0.15 * presentation.expressionWeight);
      break;
    case "searching":
      expressions.setValue("surprised", 0.15 * presentation.expressionWeight);
      break;
    case "focused":
      expressions.setValue("relaxed", 0.1 * presentation.expressionWeight);
      break;
    case "neutral":
      break;
  }
}

function copyPresentation(presentation: BehaviorPresentation): BehaviorPresentation {
  return {
    ...presentation,
    attention: copyAttention(presentation.attention),
  };
}

function copyAttention(attention: ResolvedAttention): ResolvedAttention {
  return {
    ...attention,
    point: attention.point === null ? null : { ...attention.point },
  };
}
