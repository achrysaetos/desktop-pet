export const AVATARS = [
  { id: "female", label: "Female", path: "models/female.vrm" },
  { id: "male", label: "Male", path: "models/male.vrm" },
] as const;

export type AvatarId = (typeof AVATARS)[number]["id"];

export const MOTIONS = [
  {
    id: "standing_idle",
    label: "Standing Idle",
    path: "motions/standing_idle.vrma",
    role: "persistent",
  },
  {
    id: "arms_hip_hop_dance",
    label: "Arms Hip Hop Dance",
    path: "motions/arms_hip_hop_dance.vrma",
    role: "oneShot",
  },
  {
    id: "snake_hip_hop_dance",
    label: "Snake Hip Hop Dance",
    path: "motions/snake_hip_hop_dance.vrma",
    role: "oneShot",
  },
  {
    id: "talking",
    label: "Talking",
    path: "motions/talking.vrma",
    role: "oneShot",
  },
  {
    id: "thoughtful_head_nod",
    label: "Thoughtful Head Nod",
    path: "motions/thoughtful_head_nod.vrma",
    role: "oneShot",
  },
  {
    id: "thoughtful_head_shake",
    label: "Thoughtful Head Shake",
    path: "motions/thoughtful_head_shake.vrma",
    role: "oneShot",
  },
] as const;

export type MotionId = (typeof MOTIONS)[number]["id"];
export type MotionRole = (typeof MOTIONS)[number]["role"];

export const PERSISTENT_MOTION_ID = "standing_idle" as const;
export const ONE_SHOT_MOTION_IDS = [
  "arms_hip_hop_dance",
  "snake_hip_hop_dance",
  "talking",
  "thoughtful_head_nod",
  "thoughtful_head_shake",
] as const satisfies readonly MotionId[];

export function avatarDefinition(id: AvatarId): (typeof AVATARS)[number] {
  const definition = AVATARS.find((candidate) => candidate.id === id);

  if (definition === undefined) {
    throw new Error(`Unknown avatar: ${id}`);
  }

  return definition;
}

export function motionDefinition(id: MotionId): (typeof MOTIONS)[number] {
  const definition = MOTIONS.find((candidate) => candidate.id === id);

  if (definition === undefined) {
    throw new Error(`Unknown motion: ${id}`);
  }

  return definition;
}
