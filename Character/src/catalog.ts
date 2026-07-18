import {
  AVATARS,
  DEFAULT_IDLE_MOTION_ID,
  MOTIONS,
  motionDefinition,
  type AvatarId,
  type AvatarDefinition,
  type MotionId,
} from "./motionManifest";

export {
  AVATARS,
  DEFAULT_IDLE_MOTION_ID,
  MOTIONS,
  motionDefinition,
  type AvatarId,
  type AvatarDefinition,
  type MotionId,
};

export const PERSISTENT_MOTION_ID = DEFAULT_IDLE_MOTION_ID;
export const ONE_SHOT_MOTION_IDS = MOTIONS
  .filter((motion) => motion.loop === "once")
  .map((motion) => motion.id);

export function avatarDefinition(id: AvatarId): AvatarDefinition {
  const definition = AVATARS.find((candidate) => candidate.id === id);
  if (definition === undefined) {
    throw new Error(`Unknown avatar: ${id}`);
  }
  return definition;
}

export function persistentMotionFor(id: MotionId): MotionId {
  return motionDefinition(id).loop === "repeat" ? id : PERSISTENT_MOTION_ID;
}
