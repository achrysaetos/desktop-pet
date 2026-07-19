import rawManifest from "../motion-manifest.json";

export type MotionId = string;
export type AvatarId = "female" | "male";
export type MotionAvailability = "enabled" | "explicitOnly" | "quarantined";

export interface AvatarDefinition {
  id: AvatarId;
  label: string;
  path: string;
}

export interface MotionDefinition {
  id: MotionId;
  label: string;
  path: string;
  family: string;
  role: "idle" | "gesture" | "dance";
  loop: "repeat" | "once";
  energy: number;
  intensity: number;
  fadeInMilliseconds: number;
  fadeOutMilliseconds: number;
  transitionClass: "neutral" | "expansive";
  rootPolicy: "inPlace";
  cooldownFamily: string;
  reducedMotionSafe: boolean;
  preload: "bootstrap" | "lazy";
  availability: MotionAvailability;
  premise: "none" | "phone" | "music";
}

export interface MotionManifest {
  avatars: readonly AvatarDefinition[];
  defaultIdleMotionId: MotionId;
  motions: readonly MotionDefinition[];
}

const AVATAR_IDS = ["female", "male"] as const;
const ROLES = ["idle", "gesture", "dance"] as const;
const LOOPS = ["repeat", "once"] as const;
const TRANSITION_CLASSES = ["neutral", "expansive"] as const;
const ROOT_POLICIES = ["inPlace"] as const;
const PRELOADS = ["bootstrap", "lazy"] as const;
const AVAILABILITIES = ["enabled", "explicitOnly", "quarantined"] as const;
const PREMISES = ["none", "phone", "music"] as const;
const FAMILIES = [
  "idle",
  "speak",
  "acknowledge",
  "recover",
  "dance",
  "celebrate",
  "attention",
  "social",
  "cognitive",
  "survey",
  "self-adjust",
  "play",
] as const;
const MOTION_ID = /^[a-z][a-z0-9_]*$/;
const RELATIVE_PATH = /^(?:motions|motions-v2|dances)\/[^/]+\.vrma$/;
const AVATAR_PATH = /^models\/[a-z]+\.vrm$/;
const MAX_FADE_MILLISECONDS = 5_000;

const manifest = parseMotionManifest(rawManifest);
const motionById = new Map(manifest.motions.map((motion) => [motion.id, motion]));

export const AVATARS = manifest.avatars;
export const MOTIONS = manifest.motions;
export const DEFAULT_IDLE_MOTION_ID = manifest.defaultIdleMotionId;
const BOOTSTRAP_MOTIONS = Object.freeze(
  MOTIONS.filter((motion) => motion.preload === "bootstrap"),
);
const PRODUCTION_MOTIONS = Object.freeze(
  MOTIONS.filter((motion) => motion.availability !== "quarantined"),
);

export function parseMotionManifest(value: unknown): MotionManifest {
  if (!hasExactKeys(value, ["avatars", "defaultIdleMotionId", "motions"])) {
    throw new Error("Motion manifest must have exactly avatars, defaultIdleMotionId, and motions");
  }
  if (!Array.isArray(value.avatars) || !Array.isArray(value.motions)) {
    throw new Error("Motion manifest avatars and motions must be arrays");
  }

  const avatars = value.avatars.map(parseAvatar);
  const motions = value.motions.map(parseMotion);
  validateManifest(avatars, motions, value.defaultIdleMotionId);

  return Object.freeze({
    avatars: Object.freeze(avatars),
    defaultIdleMotionId: value.defaultIdleMotionId,
    motions: Object.freeze(motions),
  });
}

export function motionId(value: string): MotionId {
  if (!motionById.has(value)) {
    throw new Error(`Unknown motion: ${value}`);
  }
  return value;
}

export function motionDefinition(id: MotionId): MotionDefinition {
  const definition = motionById.get(id);
  if (definition === undefined) {
    throw new Error(`Unknown motion: ${id}`);
  }
  return definition;
}

export function bootstrapMotions(): readonly MotionDefinition[] {
  return BOOTSTRAP_MOTIONS;
}

export function productionMotions(): readonly MotionDefinition[] {
  return PRODUCTION_MOTIONS;
}

function parseAvatar(value: unknown): AvatarDefinition {
  if (!hasExactKeys(value, ["id", "label", "path"]) ||
    !isOneOf(value.id, AVATAR_IDS) ||
    !isNonEmptyString(value.label) ||
    !isAvatarPath(value.path)) {
    throw new Error("Invalid avatar definition");
  }
  return Object.freeze({ id: value.id, label: value.label, path: value.path });
}

function parseMotion(value: unknown): MotionDefinition {
  if (!hasExactKeys(value, [
    "id",
    "label",
    "path",
    "family",
    "role",
    "loop",
    "energy",
    "intensity",
    "fadeInMilliseconds",
    "fadeOutMilliseconds",
    "transitionClass",
    "rootPolicy",
    "cooldownFamily",
    "reducedMotionSafe",
    "preload",
    "availability",
    "premise",
  ]) ||
    !isMotionId(value.id) ||
    !isNonEmptyString(value.label) ||
    !isMotionPath(value.path) ||
    !isOneOf(value.family, FAMILIES) ||
    !isOneOf(value.role, ROLES) ||
    !isOneOf(value.loop, LOOPS) ||
    !isUnitInterval(value.energy) ||
    !isUnitInterval(value.intensity) ||
    !isFadeMilliseconds(value.fadeInMilliseconds) ||
    !isFadeMilliseconds(value.fadeOutMilliseconds) ||
    !isOneOf(value.transitionClass, TRANSITION_CLASSES) ||
    !isOneOf(value.rootPolicy, ROOT_POLICIES) ||
    !isOneOf(value.cooldownFamily, FAMILIES) ||
    typeof value.reducedMotionSafe !== "boolean" ||
    !isOneOf(value.preload, PRELOADS) ||
    !isOneOf(value.availability, AVAILABILITIES) ||
    !isOneOf(value.premise, PREMISES)) {
    throw new Error("Invalid motion definition");
  }

  if (
    (value.role === "idle" && value.loop !== "repeat") ||
    (value.role !== "idle" && value.loop !== "once") ||
    (value.role === "dance" && value.reducedMotionSafe) ||
    (value.preload === "bootstrap" &&
      (value.availability !== "enabled" || value.premise !== "none"))
  ) {
    throw new Error("Incompatible motion metadata");
  }

  return Object.freeze({
    id: value.id,
    label: value.label,
    path: value.path,
    family: value.family,
    role: value.role,
    loop: value.loop,
    energy: value.energy,
    intensity: value.intensity,
    fadeInMilliseconds: value.fadeInMilliseconds,
    fadeOutMilliseconds: value.fadeOutMilliseconds,
    transitionClass: value.transitionClass,
    rootPolicy: value.rootPolicy,
    cooldownFamily: value.cooldownFamily,
    reducedMotionSafe: value.reducedMotionSafe,
    preload: value.preload,
    availability: value.availability,
    premise: value.premise,
  });
}

function validateManifest(
  avatars: readonly AvatarDefinition[],
  motions: readonly MotionDefinition[],
  defaultIdleMotionId: unknown,
): asserts defaultIdleMotionId is MotionId {
  if (
    avatars.length !== AVATAR_IDS.length ||
    avatars.some((avatar, index) => avatar.id !== AVATAR_IDS[index]) ||
    new Set(avatars.map((avatar) => avatar.path)).size !== avatars.length
  ) {
    throw new Error("Motion manifest must define female and male avatars exactly once");
  }
  if (motions.length !== 52 || new Set(motions.map((motion) => motion.id)).size !== motions.length ||
    new Set(motions.map((motion) => motion.path)).size !== motions.length) {
    throw new Error("Motion manifest must define 52 unique motions and paths");
  }
  if (!motions.some((motion) => motion.preload === "bootstrap" && motion.role === "idle")) {
    throw new Error("Motion manifest must define a bootstrap idle motion");
  }
  if (typeof defaultIdleMotionId !== "string") {
    throw new Error("Motion manifest default idle must be a motion ID");
  }
  const defaultMotion = motions.find((motion) => motion.id === defaultIdleMotionId);
  if (defaultMotion === undefined || defaultMotion.role !== "idle") {
    throw new Error("Motion manifest default idle must name an idle motion");
  }
}

function hasExactKeys<K extends string>(
  value: unknown,
  keys: readonly K[],
): value is Record<K, unknown> {
  if (!isRecord(value)) {
    return false;
  }
  const actualKeys = Object.keys(value);
  return (
    actualKeys.length === keys.length &&
    keys.every((key) => Object.prototype.hasOwnProperty.call(value, key))
  );
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isOneOf<const T extends string>(value: unknown, values: readonly T[]): value is T {
  return typeof value === "string" && values.includes(value as T);
}

function isNonEmptyString(value: unknown): value is string {
  return typeof value === "string" && value.trim().length > 0;
}

function isMotionId(value: unknown): value is MotionId {
  return typeof value === "string" && MOTION_ID.test(value);
}

function isMotionPath(value: unknown): value is string {
  return typeof value === "string" && RELATIVE_PATH.test(value);
}

function isAvatarPath(value: unknown): value is string {
  return typeof value === "string" && AVATAR_PATH.test(value);
}

function isUnitInterval(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value) && value >= 0 && value <= 1;
}

function isFadeMilliseconds(value: unknown): value is number {
  return (
    typeof value === "number" &&
    Number.isInteger(value) &&
    value >= 0 &&
    value <= MAX_FADE_MILLISECONDS
  );
}
