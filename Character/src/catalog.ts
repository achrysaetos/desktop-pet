import {
  PRODUCTION_MOTIONS,
  type ProductionMotionId,
} from "./productionMotionCatalog.generated";
import type { DevelopmentMotionId } from "./developmentMotionCatalog.generated";
import type { MotionDefinition } from "./motionCatalogTypes.generated";

export {
  PRODUCTION_MOTIONS,
};
export type {
  MotionAvailability,
  MotionDefinition,
  MotionLoop,
  MotionRole,
} from "./motionCatalogTypes.generated";
export type { DevelopmentMotionId } from "./developmentMotionCatalog.generated";
export type { ProductionMotionId } from "./productionMotionCatalog.generated";

export const AVATARS = [
  { id: "female", label: "Female", path: "models/female.vrm" },
  { id: "male", label: "Male", path: "models/male.vrm" },
] as const;

export type AvatarId = (typeof AVATARS)[number]["id"];
export type MotionId = DevelopmentMotionId;

// Compatibility alias for production-only consumers. Development tooling uses
// DEVELOPMENT_MOTIONS explicitly and quarantine has no callable catalog.
export const MOTIONS = PRODUCTION_MOTIONS;
export const PERSISTENT_MOTION_ID = "breathing_idle" as const satisfies ProductionMotionId;
export const ONE_SHOT_MOTION_IDS = [
  "acknowledging",
  "fist_pump",
  "hand_raising",
  "thinking",
  "thoughtful_head_shake",
  "weight_shift",
] as const satisfies readonly ProductionMotionId[];

export function avatarDefinition(id: AvatarId): (typeof AVATARS)[number] {
  const definition = AVATARS.find((candidate) => candidate.id === id);
  if (definition === undefined) {
    throw new Error(`Unknown avatar: ${id}`);
  }
  return definition;
}

export function motionDefinition(
  definitions: readonly MotionDefinition[],
  id: string,
): MotionDefinition | undefined {
  return definitions.find((candidate) => candidate.id === id);
}
