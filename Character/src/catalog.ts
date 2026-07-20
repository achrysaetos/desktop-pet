import {
  GENERATED_AVATARS,
  GENERATED_MOTIONS,
  GENERATED_QUARANTINED_MOTIONS,
} from "./catalog.generated";

export const AVATARS = GENERATED_AVATARS;
export const MOTIONS = GENERATED_MOTIONS;
export const QUARANTINED_MOTIONS = GENERATED_QUARANTINED_MOTIONS;
export type AvatarId = (typeof AVATARS)[number]["id"];
type MotionDefinition = (typeof MOTIONS)[number];
export type MotionId = MotionDefinition["id"];
export type PersistentMotionId = Extract<MotionDefinition, { role: "persistent" }>["id"];
export type OneShotMotionId = Extract<MotionDefinition, { role: "oneShot" }>["id"];

export const PERSISTENT_MOTION_ID: PersistentMotionId = "standing_idle";
export const ONE_SHOT_MOTION_IDS = MOTIONS
  .filter((motion): motion is Extract<MotionDefinition, { role: "oneShot" }> =>
    motion.role === "oneShot"
  )
  .map(({ id }) => id);

export function avatarDefinition(id: AvatarId): (typeof AVATARS)[number] {
  const definition = AVATARS.find((candidate) => candidate.id === id);

  if (definition === undefined) {
    throw new Error(`Unknown avatar: ${id}`);
  }

  return definition;
}

export function motionDefinition(id: MotionId): MotionDefinition {
  const definition = MOTIONS.find((candidate) => candidate.id === id);

  if (definition === undefined) {
    throw new Error(`Unknown motion: ${id}`);
  }

  return definition;
}

export function persistentMotionFor(
  _id: "standing_idle" | "talking",
): PersistentMotionId {
  return PERSISTENT_MOTION_ID;
}
