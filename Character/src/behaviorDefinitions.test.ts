import { describe, expect, it } from "vitest";

import { MOTIONS, motionDefinition } from "./motionManifest";
import {
  BEHAVIOR_DEFINITIONS,
  type BehaviorId,
} from "./behaviorDefinitions";

const DANCE_IDS = MOTIONS.filter(({ role }) => role === "dance").map(({ id }) => id);

const EXPECTED_MOTIONS: Record<BehaviorId, readonly string[]> = {
  quietPresence: [
    "standing_idle",
    "v2_breathing_idle",
    "v2_standard_idle",
    "v2_idle",
    "v2_happy_idle",
  ],
  acknowledge: [
    "nod",
    "v2_acknowledging",
    "v2_head_nod_yes",
    "v2_lengthy_head_nod",
    "v2_thoughtful_head_nod",
  ],
  requestAttention: ["v2_hand_raising", "v2_reacting", "v2_acknowledging"],
  greet: [
    "v2_standing_greeting",
    "v2_quick_formal_bow",
    "v2_salute",
    "v2_bashful",
    "v2_thankful",
  ],
  think: ["v2_thinking", "v2_plotting", "v2_looking_down", "v2_looking"],
  survey: ["v2_look_around", "v2_looking", "v2_looking_behind"],
  selfAdjust: [
    "v2_weight_shift",
    "v2_neck_stretching",
    "v2_shoulder_rubbing",
    "v2_yawn",
    "v2_bored",
  ],
  celebrate: [
    "v2_happy",
    "v2_excited",
    "v2_fist_pump",
    "v2_clapping",
    "v2_cheering",
    "v2_victory",
    ...DANCE_IDS,
  ],
  recover: [
    "head_shake",
    "v2_shaking_head_no",
    "v2_thoughtful_head_shake",
    "v2_pouting",
    "v2_wiping_sweat",
    "v2_relieved_sigh",
  ],
  play: ["v2_texting", "v2_listening_to_music", ...DANCE_IDS],
  speakGesture: ["talking", "v2_talking"],
};

const EXPECTED_NUMBERS: Record<
  BehaviorId,
  {
    debt: number;
    effects: Record<string, number>;
    cooldown: number;
    age: number;
    state: Record<string, number>;
    traits: Record<string, number>;
  }
> = {
  quietPresence: { debt: 0, effects: {}, cooldown: 0, age: 15_000, state: {}, traits: {} },
  acknowledge: {
    debt: 0.02,
    effects: { engagement: 0.05 },
    cooldown: 5_000,
    age: 8_000,
    state: { engagement: 0.6 },
    traits: { sociability: 0.4 },
  },
  requestAttention: {
    debt: 0.05,
    effects: { engagement: 0.1 },
    cooldown: 8_000,
    age: 15_000,
    state: { engagement: 0.8 },
    traits: { expressiveness: 0.2 },
  },
  greet: {
    debt: 0.05,
    effects: { engagement: 0.1, valence: 0.05 },
    cooldown: 600_000,
    age: 15_000,
    state: { engagement: 0.4 },
    traits: { sociability: 0.8 },
  },
  think: {
    debt: 0.03,
    effects: { energy: -0.03, engagement: 0.05 },
    cooldown: 30_000,
    age: 15_000,
    state: { engagement: 0.8 },
    traits: { curiosity: 0.4 },
  },
  survey: {
    debt: 0.05,
    effects: { energy: -0.03, restlessness: -0.2 },
    cooldown: 45_000,
    age: 15_000,
    state: { restlessness: 0.8 },
    traits: { curiosity: 0.8 },
  },
  selfAdjust: {
    debt: 0.05,
    effects: { energy: -0.05, restlessness: -0.35 },
    cooldown: 60_000,
    age: 15_000,
    state: { restlessness: 1 },
    traits: { vitality: 0.2 },
  },
  celebrate: {
    debt: 0.25,
    effects: { energy: -0.2, valence: 0.25 },
    cooldown: 30_000,
    age: 10_000,
    state: { energy: 0.8, valence: 0.6 },
    traits: { expressiveness: 0.8 },
  },
  recover: {
    debt: 0.05,
    effects: { energy: -0.05, valenceRecovery: 0.15 },
    cooldown: 10_000,
    age: 12_000,
    state: { valence: -1 },
    traits: { vitality: 0.2 },
  },
  play: {
    debt: 0.2,
    effects: { energy: -0.25, restlessness: -0.2, valence: 0.1 },
    cooldown: 60_000,
    age: 30_000,
    state: { energy: 0.7, restlessness: 0.4 },
    traits: { curiosity: 0.6, expressiveness: 0.7 },
  },
  speakGesture: {
    debt: 0.03,
    effects: { energy: -0.03, engagement: 0.03 },
    cooldown: 8_000,
    age: 5_000,
    state: { engagement: 0.7 },
    traits: { sociability: 0.4 },
  },
};

describe("behavior definitions", () => {
  it("defines the exact eleven semantic behaviors and curated motion families", () => {
    expect(BEHAVIOR_DEFINITIONS).toHaveLength(11);
    expect(BEHAVIOR_DEFINITIONS.map(({ id }) => id)).toEqual(Object.keys(EXPECTED_MOTIONS));
    for (const definition of BEHAVIOR_DEFINITIONS) {
      expect(definition.motions).toEqual(EXPECTED_MOTIONS[definition.id]);
      for (const id of definition.motions) {
        expect(motionDefinition(id).id).toBe(id);
      }
    }
  });

  it("keeps quarantined and premise-sensitive motion out of autonomous behavior", () => {
    for (const definition of BEHAVIOR_DEFINITIONS) {
      for (const id of definition.motions) {
        const motion = motionDefinition(id);
        if (motion.availability === "quarantined") {
          expect(definition.causes).toEqual(["explicit"]);
        }
        if (motion.premise !== "none") {
          expect(definition.id).toBe("play");
          expect(definition.causes).toEqual(["explicit"]);
        }
      }
    }
  });

  it("keeps dances in celebration or explicit play only", () => {
    for (const definition of BEHAVIOR_DEFINITIONS) {
      for (const id of definition.motions) {
        if (motionDefinition(id).role === "dance") {
          expect(["celebrate", "play"]).toContain(definition.id);
        }
      }
    }
  });

  it("keeps quiet presence procedural-capable without a required one-shot", () => {
    const quiet = BEHAVIOR_DEFINITIONS.find(({ id }) => id === "quietPresence")!;
    expect(quiet.reducedMotion).toEqual({ kind: "procedural" });
    expect(quiet.motions.every((id) => motionDefinition(id).loop === "repeat")).toBe(true);
  });

  it("restricts recovery to negative-valence drive or failure/interruption recovery", () => {
    const recover = BEHAVIOR_DEFINITIONS.find(({ id }) => id === "recover")!;
    expect(recover.causes).toEqual(["drive", "recovery"]);
    expect(recover.causes).not.toContain("event");
  });

  it("provides valid reduced-motion handling and finite bounded tuning", () => {
    for (const definition of BEHAVIOR_DEFINITIONS) {
      expect(["allow", "substitute", "procedural"]).toContain(definition.reducedMotion.kind);
      if (definition.reducedMotion.kind === "substitute") {
        const substitute = motionDefinition(definition.reducedMotion.motion!);
        expect(substitute.reducedMotionSafe).toBe(true);
      }
      expect(Number.isFinite(definition.minimumEnergy)).toBe(true);
      expect(definition.minimumEnergy).toBeGreaterThanOrEqual(0);
      expect(definition.minimumEnergy).toBeLessThanOrEqual(1);
      expect(Number.isFinite(definition.motionDebtCost)).toBe(true);
      expect(definition.motionDebtCost).toBeGreaterThanOrEqual(0);
      expect(definition.motionDebtCost).toBeLessThanOrEqual(0.75);
      expect(Number.isFinite(definition.repetitionPenalty)).toBe(true);
      expect(definition.repetitionPenalty).toBeGreaterThanOrEqual(0);
      for (const affinity of [
        ...Object.values(definition.stateAffinity),
        ...Object.values(definition.traitAffinity),
      ]) {
        expect(Number.isFinite(affinity)).toBe(true);
        expect(affinity).toBeGreaterThanOrEqual(-1);
        expect(affinity).toBeLessThanOrEqual(1);
      }
    }
  });

  it("uses the specified costs, effects, cooldowns, ages, and sparse affinities", () => {
    for (const definition of BEHAVIOR_DEFINITIONS) {
      const expected = EXPECTED_NUMBERS[definition.id];
      expect(definition.motionDebtCost).toBe(expected.debt);
      expect(definition.effects).toEqual(expected.effects);
      expect(definition.cooldownMilliseconds).toBe(expected.cooldown);
      expect(definition.maximumAgeMilliseconds).toBe(expected.age);
      expect(definition.stateAffinity).toEqual(expected.state);
      expect(definition.traitAffinity).toEqual(expected.traits);
    }
  });
});
