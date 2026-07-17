import type { VRM } from "@pixiv/three-vrm";

import type { AttentionMode, Mood } from "./runtimeProtocol";

const BLINK_INTERVAL_MINIMUM = 2.5;
const BLINK_INTERVAL_RANGE = 3.5;
const BLINK_DURATION = 0.16;
const DOUBLE_BLINK_OFFSET = 0.24;
const DOUBLE_BLINK_CHANCE = 0.1;
const NORMAL_GAZE_YAW = degrees(18);
const NORMAL_GAZE_PITCH = degrees(12);
const REDUCED_GAZE_YAW = degrees(6);
const REDUCED_GAZE_PITCH = degrees(4);

export const OWNED_EXPRESSION_CHANNELS = [
  "happy",
  "sad",
  "surprised",
  "blink",
  "aa",
  "ih",
  "ou",
  "ee",
  "oh",
] as const;

type ExpressionChannel = (typeof OWNED_EXPRESSION_CHANNELS)[number];
type ExpressionWeights = Record<ExpressionChannel, number>;
type RandomSource = () => number;

export interface GazeAngles {
  yaw: number;
  pitch: number;
}

export interface ProceduralFrame {
  gaze: GazeAngles;
  expressions: ExpressionWeights;
}

export class BlinkController {
  private elapsed = 0;
  private nextBlinkAt: number;
  private blinkStarts: number[] = [];

  public constructor(private readonly random: RandomSource = Math.random) {
    this.nextBlinkAt = this.nextInterval();
  }

  public update(delta: number): number {
    this.elapsed += Math.max(0, delta);
    if (this.blinkStarts.length === 0 && this.elapsed >= this.nextBlinkAt) {
      const first = this.nextBlinkAt;
      this.blinkStarts =
        clampUnit(this.random()) < DOUBLE_BLINK_CHANCE
          ? [first, first + DOUBLE_BLINK_OFFSET]
          : [first];
      const last = this.blinkStarts[this.blinkStarts.length - 1] ?? first;
      this.nextBlinkAt = last + BLINK_DURATION + this.nextInterval();
    }

    let weight = 0;
    for (const start of this.blinkStarts) {
      weight = Math.max(weight, blinkEnvelope(this.elapsed - start));
    }
    const last = this.blinkStarts[this.blinkStarts.length - 1];
    if (last !== undefined && this.elapsed > last + BLINK_DURATION) {
      this.blinkStarts = [];
    }
    return weight;
  }

  private nextInterval(): number {
    return (
      BLINK_INTERVAL_MINIMUM +
      BLINK_INTERVAL_RANGE * clampUnit(this.random())
    );
  }
}

export class GazeController {
  private targetX = 0;
  private targetY = 0;
  private active = false;
  private yaw = 0;
  private pitch = 0;

  public setTarget(x: number, y: number, active: boolean): void {
    this.targetX = clamp(x, -1, 1);
    this.targetY = clamp(y, -1, 1);
    this.active = active;
  }

  public update(
    delta: number,
    reduceMotion: boolean,
    attentionEnabled = true,
  ): GazeAngles {
    const maximumYaw = reduceMotion ? REDUCED_GAZE_YAW : NORMAL_GAZE_YAW;
    const maximumPitch = reduceMotion
      ? REDUCED_GAZE_PITCH
      : NORMAL_GAZE_PITCH;
    const targetYaw =
      this.active && attentionEnabled ? this.targetX * maximumYaw : 0;
    const targetPitch =
      this.active && attentionEnabled ? -this.targetY * maximumPitch : 0;
    const blend = 1 - Math.exp(-12 * Math.max(0, delta));
    this.yaw += (targetYaw - this.yaw) * blend;
    this.pitch += (targetPitch - this.pitch) * blend;
    this.yaw = clamp(this.yaw, -maximumYaw, maximumYaw);
    this.pitch = clamp(this.pitch, -maximumPitch, maximumPitch);
    return { yaw: this.yaw, pitch: this.pitch };
  }
}

class VisemeController {
  private phase = 0;

  public update(
    delta: number,
    speaking: boolean,
    reduceMotion: boolean,
  ): Pick<ExpressionWeights, "aa" | "ih" | "ou" | "ee" | "oh"> {
    const weights = { aa: 0, ih: 0, ou: 0, ee: 0, oh: 0 };
    if (!speaking) {
      this.phase = 0;
      return weights;
    }

    this.phase += Math.max(0, delta);
    const channels = ["aa", "ih", "ou", "ee", "oh"] as const;
    const channel = channels[Math.floor(this.phase * 7) % channels.length]!;
    const maximum = reduceMotion ? 0.24 : 0.42;
    weights[channel] = maximum * (0.75 + 0.25 * Math.sin(this.phase * 11));
    return weights;
  }
}

class ExpressionController {
  private readonly weights = zeroExpressions();

  public update(
    delta: number,
    mood: Mood,
    blink: number,
    visemes: Pick<ExpressionWeights, "aa" | "ih" | "ou" | "ee" | "oh">,
  ): ExpressionWeights {
    const targets = emotionTargets(mood);
    const blend = 1 - Math.exp(-8 * Math.max(0, delta));
    for (const channel of ["happy", "sad", "surprised"] as const) {
      this.weights[channel] +=
        (targets[channel] - this.weights[channel]) * blend;
    }
    this.weights.blink = clampUnit(blink);
    for (const channel of ["aa", "ih", "ou", "ee", "oh"] as const) {
      this.weights[channel] = clampUnit(visemes[channel]);
    }
    return { ...this.weights };
  }
}

export class ProceduralLife {
  private readonly blink: BlinkController;
  private readonly gaze = new GazeController();
  private readonly viseme = new VisemeController();
  private readonly expression = new ExpressionController();
  private reduceMotion = false;
  private mood: Mood = "neutral";
  private speaking = false;
  private attention: AttentionMode = "none";

  public constructor(random: RandomSource = Math.random) {
    this.blink = new BlinkController(random);
  }

  public configure(reduceMotion: boolean): void {
    this.reduceMotion = reduceMotion;
  }

  public setIntent(
    mood: Mood,
    speaking: boolean,
    attention: AttentionMode,
  ): void {
    this.mood = mood;
    this.speaking = speaking;
    this.attention = attention;
  }

  public setAttentionTarget(x: number, y: number, active: boolean): void {
    this.gaze.setTarget(x, y, active);
  }

  public update(delta: number): ProceduralFrame {
    const blink = this.blink.update(delta);
    const gaze = this.gaze.update(
      delta,
      this.reduceMotion,
      this.attention !== "none",
    );
    const visemes = this.viseme.update(
      delta,
      this.speaking,
      this.reduceMotion,
    );
    const expressions = this.expression.update(
      delta,
      this.mood,
      blink,
      visemes,
    );
    return { gaze, expressions };
  }
}

export function applyProceduralFrame(vrm: VRM, frame: ProceduralFrame): void {
  for (const channel of OWNED_EXPRESSION_CHANNELS) {
    vrm.expressionManager?.setValue(channel, frame.expressions[channel]);
  }
  const lookAt = vrm.lookAt;
  if (lookAt != null) {
    lookAt.autoUpdate = false;
    lookAt.yaw = radiansToDegrees(frame.gaze.yaw);
    lookAt.pitch = radiansToDegrees(frame.gaze.pitch);
  }
}

function emotionTargets(
  mood: Mood,
): Pick<ExpressionWeights, "happy" | "sad" | "surprised"> {
  switch (mood) {
    case "pleased":
      return { happy: 0.65, sad: 0, surprised: 0 };
    case "concerned":
      return { happy: 0, sad: 0.55, surprised: 0 };
    case "surprised":
      return { happy: 0, sad: 0, surprised: 0.65 };
    case "curious":
      return { happy: 0, sad: 0, surprised: 0.15 };
    case "neutral":
    case "focused":
      return { happy: 0, sad: 0, surprised: 0 };
  }
}

function zeroExpressions(): ExpressionWeights {
  return {
    happy: 0,
    sad: 0,
    surprised: 0,
    blink: 0,
    aa: 0,
    ih: 0,
    ou: 0,
    ee: 0,
    oh: 0,
  };
}

function blinkEnvelope(elapsed: number): number {
  if (elapsed < 0 || elapsed > BLINK_DURATION) {
    return 0;
  }
  return 1 - Math.abs(elapsed / (BLINK_DURATION / 2) - 1);
}

function degrees(value: number): number {
  return (value * Math.PI) / 180;
}

function radiansToDegrees(value: number): number {
  return (value * 180) / Math.PI;
}

function clampUnit(value: number): number {
  return clamp(value, 0, 1);
}

function clamp(value: number, minimum: number, maximum: number): number {
  return Math.min(maximum, Math.max(minimum, value));
}
