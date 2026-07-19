import type { AttentionTarget } from "./attentionController";
import type { LifeEffect, LifeState } from "./lifeState";
import {
  MOTIONS,
  motionId,
  type MotionId,
} from "./motionManifest";
import type { CharacterTemperament } from "./protocol";

export const BEHAVIOR_IDS = [
  "quietPresence",
  "acknowledge",
  "requestAttention",
  "greet",
  "think",
  "survey",
  "selfAdjust",
  "celebrate",
  "recover",
  "play",
  "speakGesture",
] as const;

export type BehaviorId = typeof BEHAVIOR_IDS[number];

export const BEHAVIOR_CAUSE_KINDS = [
  "event",
  "mode",
  "interaction",
  "drive",
  "recovery",
  "explicit",
] as const;

export type BehaviorCauseKind = typeof BEHAVIOR_CAUSE_KINDS[number];

export type BehaviorExpression =
  | "subdued"
  | "searching"
  | "neutral"
  | "focused"
  | "surprised"
  | "sad"
  | "happy";

export interface BehaviorDefinition {
  id: BehaviorId;
  family: string;
  causes: readonly BehaviorCauseKind[];
  motions: readonly MotionId[];
  notice: { attention: AttentionTarget; expression: BehaviorExpression };
  settle: { attention: AttentionTarget; expression: BehaviorExpression; idleFamily: string };
  stateAffinity: Partial<Record<keyof LifeState, number>>;
  traitAffinity: Partial<Record<keyof Omit<CharacterTemperament, "seed">, number>>;
  minimumEnergy: number;
  motionDebtCost: number;
  effects: LifeEffect;
  cooldownMilliseconds: number;
  repetitionPenalty: number;
  interruption: "immediate" | "afterNotice" | "finishPerform";
  maximumAgeMilliseconds: number;
  reducedMotion: { kind: "allow" | "substitute" | "procedural"; motion?: MotionId };
}

const ALL_CAUSES = [...BEHAVIOR_CAUSE_KINDS];
const DANCE_MOTIONS = MOTIONS
  .filter(({ role }) => role === "dance")
  .map(({ id }) => id);

export const BEHAVIOR_DEFINITIONS: readonly BehaviorDefinition[] = Object.freeze([
  defineBehavior({
    id: "quietPresence",
    family: "idle",
    causes: ALL_CAUSES,
    motions: motions(
      "standing_idle",
      "v2_breathing_idle",
      "v2_standard_idle",
      "v2_idle",
      "v2_happy_idle",
    ),
    notice: { attention: "ambient", expression: "neutral" },
    settle: { attention: "neutral", expression: "neutral", idleFamily: "idle" },
    stateAffinity: {},
    traitAffinity: {},
    minimumEnergy: 0,
    motionDebtCost: 0,
    effects: {},
    cooldownMilliseconds: 0,
    repetitionPenalty: 0,
    interruption: "afterNotice",
    maximumAgeMilliseconds: 15_000,
    reducedMotion: { kind: "procedural" },
  }),
  defineBehavior({
    id: "acknowledge",
    family: "acknowledge",
    causes: ["event", "mode", "interaction"],
    motions: motions(
      "nod",
      "v2_acknowledging",
      "v2_head_nod_yes",
      "v2_lengthy_head_nod",
      "v2_thoughtful_head_nod",
    ),
    notice: { attention: "user", expression: "neutral" },
    settle: { attention: "user", expression: "neutral", idleFamily: "idle" },
    stateAffinity: { engagement: 0.6 },
    traitAffinity: { sociability: 0.4 },
    minimumEnergy: 0.05,
    motionDebtCost: 0.02,
    effects: { engagement: 0.05 },
    cooldownMilliseconds: 5_000,
    repetitionPenalty: 0.15,
    interruption: "finishPerform",
    maximumAgeMilliseconds: 8_000,
    reducedMotion: { kind: "substitute", motion: motionId("nod") },
  }),
  defineBehavior({
    id: "requestAttention",
    family: "attention",
    causes: ["event", "mode"],
    motions: motions("v2_hand_raising", "v2_reacting", "v2_acknowledging"),
    notice: { attention: "panel", expression: "surprised" },
    settle: { attention: "panel", expression: "focused", idleFamily: "idle" },
    stateAffinity: { engagement: 0.8 },
    traitAffinity: { expressiveness: 0.2 },
    minimumEnergy: 0.1,
    motionDebtCost: 0.05,
    effects: { engagement: 0.1 },
    cooldownMilliseconds: 8_000,
    repetitionPenalty: 0.2,
    interruption: "immediate",
    maximumAgeMilliseconds: 15_000,
    reducedMotion: { kind: "substitute", motion: motionId("v2_acknowledging") },
  }),
  defineBehavior({
    id: "greet",
    family: "social",
    causes: ["mode"],
    motions: motions(
      "v2_standing_greeting",
      "v2_quick_formal_bow",
      "v2_salute",
      "v2_bashful",
      "v2_thankful",
    ),
    notice: { attention: "user", expression: "happy" },
    settle: { attention: "user", expression: "happy", idleFamily: "idle" },
    stateAffinity: { engagement: 0.4 },
    traitAffinity: { sociability: 0.8 },
    minimumEnergy: 0.1,
    motionDebtCost: 0.05,
    effects: { engagement: 0.1, valence: 0.05 },
    cooldownMilliseconds: 600_000,
    repetitionPenalty: 0.25,
    interruption: "finishPerform",
    maximumAgeMilliseconds: 15_000,
    reducedMotion: { kind: "procedural" },
  }),
  defineBehavior({
    id: "think",
    family: "cognitive",
    causes: ["mode"],
    motions: motions("v2_thinking", "v2_plotting", "v2_looking_down", "v2_looking"),
    notice: { attention: "work", expression: "focused" },
    settle: { attention: "work", expression: "focused", idleFamily: "idle" },
    stateAffinity: { engagement: 0.8 },
    traitAffinity: { curiosity: 0.4 },
    minimumEnergy: 0.1,
    motionDebtCost: 0.03,
    effects: { energy: -0.03, engagement: 0.05 },
    cooldownMilliseconds: 30_000,
    repetitionPenalty: 0.15,
    interruption: "afterNotice",
    maximumAgeMilliseconds: 15_000,
    reducedMotion: { kind: "procedural" },
  }),
  defineBehavior({
    id: "survey",
    family: "survey",
    causes: ["drive"],
    motions: motions("v2_look_around", "v2_looking", "v2_looking_behind"),
    notice: { attention: "ambient", expression: "searching" },
    settle: { attention: "neutral", expression: "neutral", idleFamily: "idle" },
    stateAffinity: { restlessness: 0.8 },
    traitAffinity: { curiosity: 0.8 },
    minimumEnergy: 0.15,
    motionDebtCost: 0.05,
    effects: { energy: -0.03, restlessness: -0.2 },
    cooldownMilliseconds: 45_000,
    repetitionPenalty: 0.2,
    interruption: "afterNotice",
    maximumAgeMilliseconds: 15_000,
    reducedMotion: { kind: "procedural" },
  }),
  defineBehavior({
    id: "selfAdjust",
    family: "self-adjust",
    causes: ["drive"],
    motions: motions(
      "v2_weight_shift",
      "v2_neck_stretching",
      "v2_shoulder_rubbing",
      "v2_yawn",
      "v2_bored",
    ),
    notice: { attention: "neutral", expression: "subdued" },
    settle: { attention: "neutral", expression: "neutral", idleFamily: "idle" },
    stateAffinity: { restlessness: 1 },
    traitAffinity: { vitality: 0.2 },
    minimumEnergy: 0.05,
    motionDebtCost: 0.05,
    effects: { energy: -0.05, restlessness: -0.35 },
    cooldownMilliseconds: 60_000,
    repetitionPenalty: 0.2,
    interruption: "finishPerform",
    maximumAgeMilliseconds: 15_000,
    reducedMotion: { kind: "procedural" },
  }),
  defineBehavior({
    id: "celebrate",
    family: "celebrate",
    causes: ["event", "explicit"],
    motions: motions(
      "v2_happy",
      "v2_excited",
      "v2_fist_pump",
      "v2_clapping",
      "v2_cheering",
      "v2_victory",
      ...DANCE_MOTIONS,
    ),
    notice: { attention: "user", expression: "happy" },
    settle: { attention: "user", expression: "happy", idleFamily: "idle" },
    stateAffinity: { energy: 0.8, valence: 0.6 },
    traitAffinity: { expressiveness: 0.8 },
    minimumEnergy: 0.35,
    motionDebtCost: 0.25,
    effects: { energy: -0.2, valence: 0.25 },
    cooldownMilliseconds: 30_000,
    repetitionPenalty: 0.3,
    interruption: "finishPerform",
    maximumAgeMilliseconds: 10_000,
    reducedMotion: { kind: "procedural" },
  }),
  defineBehavior({
    id: "recover",
    family: "recover",
    causes: ["drive", "recovery"],
    motions: motions(
      "head_shake",
      "v2_shaking_head_no",
      "v2_thoughtful_head_shake",
      "v2_pouting",
      "v2_wiping_sweat",
      "v2_relieved_sigh",
    ),
    notice: { attention: "user", expression: "sad" },
    settle: { attention: "user", expression: "subdued", idleFamily: "idle" },
    stateAffinity: { valence: -1 },
    traitAffinity: { vitality: 0.2 },
    minimumEnergy: 0.05,
    motionDebtCost: 0.05,
    effects: { energy: -0.05, valenceRecovery: 0.15 },
    cooldownMilliseconds: 10_000,
    repetitionPenalty: 0.2,
    interruption: "immediate",
    maximumAgeMilliseconds: 12_000,
    reducedMotion: { kind: "procedural" },
  }),
  defineBehavior({
    id: "play",
    family: "play",
    causes: ["explicit"],
    motions: motions("v2_texting", "v2_listening_to_music", ...DANCE_MOTIONS),
    notice: { attention: "ambient", expression: "happy" },
    settle: { attention: "neutral", expression: "happy", idleFamily: "idle" },
    stateAffinity: { energy: 0.7, restlessness: 0.4 },
    traitAffinity: { curiosity: 0.6, expressiveness: 0.7 },
    minimumEnergy: 0.4,
    motionDebtCost: 0.2,
    effects: { energy: -0.25, restlessness: -0.2, valence: 0.1 },
    cooldownMilliseconds: 60_000,
    repetitionPenalty: 0.3,
    interruption: "finishPerform",
    maximumAgeMilliseconds: 30_000,
    reducedMotion: { kind: "procedural" },
  }),
  defineBehavior({
    id: "speakGesture",
    family: "speak",
    causes: ["mode"],
    motions: motions("talking", "v2_talking"),
    notice: { attention: "user", expression: "focused" },
    settle: { attention: "user", expression: "neutral", idleFamily: "idle" },
    stateAffinity: { engagement: 0.7 },
    traitAffinity: { sociability: 0.4 },
    minimumEnergy: 0.1,
    motionDebtCost: 0.03,
    effects: { energy: -0.03, engagement: 0.03 },
    cooldownMilliseconds: 8_000,
    repetitionPenalty: 0.15,
    interruption: "afterNotice",
    maximumAgeMilliseconds: 5_000,
    reducedMotion: { kind: "procedural" },
  }),
]);

function motions(...ids: string[]): readonly MotionId[] {
  return Object.freeze(ids.map((id) => motionId(id)));
}

function defineBehavior(input: BehaviorDefinition): BehaviorDefinition {
  return Object.freeze({
    ...input,
    causes: Object.freeze([...input.causes]),
    motions: Object.freeze([...input.motions]),
    notice: Object.freeze({ ...input.notice }),
    settle: Object.freeze({ ...input.settle }),
    stateAffinity: Object.freeze({ ...input.stateAffinity }),
    traitAffinity: Object.freeze({ ...input.traitAffinity }),
    effects: Object.freeze({ ...input.effects }),
    reducedMotion: Object.freeze({ ...input.reducedMotion }),
  });
}
