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
    role: "idleLoop",
    seam: {
      maximumPositionDelta: 0.02,
      maximumRotationRadians: 0.1,
    },
  },
  {
    id: "arms_hip_hop_dance",
    label: "Arms Hip Hop Dance",
    path: "motions/arms_hip_hop_dance.vrma",
    role: "reaction",
  },
  {
    id: "snake_hip_hop_dance",
    label: "Snake Hip Hop Dance",
    path: "motions/snake_hip_hop_dance.vrma",
    role: "reaction",
  },
  {
    id: "talking",
    label: "Talking",
    path: "motions/talking.vrma",
    role: "talkingLoop",
    seam: {
      maximumPositionDelta: 0.02,
      maximumRotationRadians: 0.1,
    },
  },
  {
    id: "thoughtful_head_nod",
    label: "Thoughtful Head Nod",
    path: "motions/thoughtful_head_nod.vrma",
    role: "reaction",
  },
  {
    id: "thoughtful_head_shake",
    label: "Thoughtful Head Shake",
    path: "motions/thoughtful_head_shake.vrma",
    role: "reaction",
  },
] as const;

export type MotionId = (typeof MOTIONS)[number]["id"];
export type MotionRole = (typeof MOTIONS)[number]["role"];
export interface LoopSeamMetadata {
  maximumPositionDelta: number;
  maximumRotationRadians: number;
}

export const PERSISTENT_MOTION_ID = "standing_idle" as const;
export const LOOPING_MOTION_IDS = [
  "standing_idle",
  "talking",
] as const satisfies readonly MotionId[];
export const ONE_SHOT_MOTION_IDS = [
  "arms_hip_hop_dance",
  "snake_hip_hop_dance",
  "thoughtful_head_nod",
  "thoughtful_head_shake",
] as const satisfies readonly MotionId[];

export function isLoopingMotion(id: MotionId): boolean {
  return motionDefinition(id).role !== "reaction";
}

export function loopSeamMetadata(id: MotionId): LoopSeamMetadata | null {
  const definition = motionDefinition(id);
  return "seam" in definition ? definition.seam : null;
}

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
