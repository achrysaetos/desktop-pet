import { Vector3 } from "three";
import type { VRM } from "@pixiv/three-vrm";

import type {
  BehaviorReaction,
  BehaviorSink,
  PersistentBehavior,
  ProceduralBehavior,
  ReactionLifecyclePhase,
} from "./behaviorDirector";
import type { AttentionCategory, ResolvedAttention } from "./attention";
import {
  BehaviorTuning,
  type AttentionTuning,
} from "./behaviorTuning";
import {
  PERSISTENT_MOTION_ID,
  type MotionId,
} from "./catalog";

export interface BehaviorMotionPort {
  requestMotion(id: MotionId): void;
  playReaction(
    id: MotionId,
    generation: number,
    lifecycle: (phase: ReactionLifecyclePhase) => void,
  ): void;
  cancelReaction(generation: number): void;
}

const DEFAULT_PERSISTENT: PersistentBehavior = {
  motion: "breathing_idle",
  expression: "neutral",
  expressionWeight: 1,
  attention: { category: "neutral", target: { x: 0.5, y: 0.5 } },
  placeholder: false,
  speaking: false,
};
const DEFAULT_PROCEDURAL: ProceduralBehavior = {
  attention: { category: "neutral", target: { x: 0.5, y: 0.5 } },
  blinkWeight: 0,
  expression: null,
  expressionWeight: 0,
  vowelWeight: 0,
};

export class VrmBehaviorApplicator implements BehaviorSink {
  private persistent = DEFAULT_PERSISTENT;
  private procedural = DEFAULT_PROCEDURAL;
  private interpolatedTarget = { x: 0.5, y: 0.5 };

  public constructor(
    private readonly motionPort: BehaviorMotionPort,
    private readonly attentionTuning: AttentionTuning = BehaviorTuning.attention,
  ) {}

  public applyPersistent(behavior: PersistentBehavior): void {
    this.persistent = {
      ...behavior,
      attention: cloneAttention(behavior.attention),
    };
    this.procedural = {
      ...this.procedural,
      attention: cloneAttention(behavior.attention),
    };
    this.motionPort.requestMotion(behavior.motion);
  }

  public applyProcedural(behavior: ProceduralBehavior): void {
    this.procedural = {
      ...behavior,
      attention: cloneAttention(behavior.attention),
    };
  }

  public playReaction(
    reaction: BehaviorReaction,
    generation: number,
    lifecycle: (phase: ReactionLifecyclePhase) => void,
  ): void {
    this.motionPort.playReaction(reaction.motion, generation, lifecycle);
  }

  public cancelReaction(generation: number): void {
    this.motionPort.cancelReaction(generation);
    this.motionPort.requestMotion(PERSISTENT_MOTION_ID);
  }

  public applyTo(vrm: VRM, deltaSeconds: number): void {
    const expressions = vrm.expressionManager;
    if (expressions !== undefined) {
      expressions.resetValues();
      applyStateExpression(
        expressions,
        this.procedural.expression === null
          ? this.persistent
          : {
              ...this.persistent,
              expression: this.procedural.expression,
              expressionWeight: this.procedural.expressionWeight,
            },
      );
      expressions.setValue("blink", this.procedural.blinkWeight);
      expressions.setValue("aa", this.procedural.vowelWeight);
    }

    const factor = gazeInterpolationFactor(
      deltaSeconds,
      this.attentionTuning.gazeTimeConstantMilliseconds,
    );
    const target = this.procedural.attention.target;
    this.interpolatedTarget = {
      x: this.interpolatedTarget.x +
        (target.x - this.interpolatedTarget.x) * factor,
      y: this.interpolatedTarget.y +
        (target.y - this.interpolatedTarget.y) * factor,
    };

    const lookAt = vrm.lookAt;
    if (lookAt === undefined) {
      return;
    }
    lookAt.autoUpdate = false;
    const worldTarget = new Vector3(
      (this.interpolatedTarget.x - 0.5) * 2,
      1.4 + (0.5 - this.interpolatedTarget.y) * 1.5,
      2.5,
    );
    vrm.scene.localToWorld(worldTarget);
    lookAt.lookAt(worldTarget);
  }
}

function cloneAttention<Category extends AttentionCategory>(
  attention: ResolvedAttention<Category>,
): ResolvedAttention<Category> {
  return {
    category: attention.category,
    target: { ...attention.target },
  };
}

function gazeInterpolationFactor(
  deltaSeconds: number,
  timeConstantMilliseconds: number,
): number {
  const elapsedMilliseconds = Number.isFinite(deltaSeconds)
    ? Math.max(0, deltaSeconds) * 1_000
    : 0;
  return 1 - Math.exp(-elapsedMilliseconds / timeConstantMilliseconds);
}

interface ExpressionWriter {
  setValue(name: string, weight: number): void;
}

function applyStateExpression(
  expressions: ExpressionWriter,
  persistent: PersistentBehavior,
): void {
  switch (persistent.expression) {
    case "sad":
      expressions.setValue("sad", persistent.expressionWeight);
      break;
    case "surprised":
      expressions.setValue("surprised", persistent.expressionWeight);
      break;
    case "subdued":
      expressions.setValue("relaxed", 0.15 * persistent.expressionWeight);
      break;
    case "searching":
      expressions.setValue("surprised", 0.15 * persistent.expressionWeight);
      break;
    case "focused":
      expressions.setValue("relaxed", 0.1 * persistent.expressionWeight);
      break;
    case "neutral":
      break;
  }
}
