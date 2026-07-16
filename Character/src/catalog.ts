export const AVATARS = [
  { id: "female", label: "Female", path: "models/female.vrm" },
  { id: "male", label: "Male", path: "models/male.vrm" },
] as const;

export type AvatarId = (typeof AVATARS)[number]["id"];

export const MOTIONS = [
  {
    id: "model_pose",
    label: "Model pose",
    path: "motions/model_pose.vrma",
    role: "persistent",
  },
  {
    id: "full_body",
    label: "Full body",
    path: "motions/full_body.vrma",
    role: "oneShot",
  },
  {
    id: "greeting",
    label: "Greeting",
    path: "motions/greeting.vrma",
    role: "oneShot",
  },
  {
    id: "peace_sign",
    label: "Peace sign",
    path: "motions/peace_sign.vrma",
    role: "oneShot",
  },
  {
    id: "shoot",
    label: "Shoot",
    path: "motions/shoot.vrma",
    role: "oneShot",
  },
  {
    id: "spin",
    label: "Spin",
    path: "motions/spin.vrma",
    role: "oneShot",
  },
  {
    id: "squat",
    label: "Squat",
    path: "motions/squat.vrma",
    role: "oneShot",
  },
] as const;

export type MotionId = (typeof MOTIONS)[number]["id"];
export type MotionRole = (typeof MOTIONS)[number]["role"];

export const PERSISTENT_MOTION_ID = "model_pose" as const;
export const ONE_SHOT_MOTION_IDS = [
  "full_body",
  "greeting",
  "peace_sign",
  "shoot",
  "spin",
  "squat",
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
