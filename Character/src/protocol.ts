export type CharacterMode =
  | "offline"
  | "connecting"
  | "needsFolder"
  | "ready"
  | "working"
  | "needsApproval"
  | "needsInput"
  | "needsAttention"
  | "unknown"
  | "error";

export type RenderPolicy = "active" | "idle" | "suspended";
export type CharacterAvatar = "female" | "male";
export type CharacterScale = "small" | "medium" | "large";
export type PanelSide = "left" | "right" | null;

export interface CharacterTemperament {
  vitality: number;
  curiosity: number;
  sociability: number;
  expressiveness: number;
  seed: bigint;
}

export interface CharacterSnapshot {
  protocolVersion: 3;
  revision: bigint;
  mode: CharacterMode;
  isStreaming: boolean;
  hasActiveTool: boolean;
  reducedMotion: boolean;
  renderPolicy: RenderPolicy;
  avatar: CharacterAvatar;
  scale: CharacterScale;
  panelSide: PanelSide;
  dancing: boolean;
  temperament: CharacterTemperament;
}

export type EventImportance = "ambient" | "normal" | "attention" | "critical";
export type TurnCompletion =
  | "external"
  | "standard"
  | "celebrationArms"
  | "celebrationSnake";

interface EventBase {
  protocolVersion: 3;
  sequence: bigint;
  importance: EventImportance;
}

export type CharacterEvent =
  | (EventBase & { kind: "turnCompleted"; completion: TurnCompletion })
  | (EventBase & { kind: "turnInterrupted" | "turnFailed" | "requestArrived" })
  | (EventBase & { kind: "explicitCelebration"; dance: "arms" | "snake" });

export interface NormalizedPointer {
  x: number;
  y: number;
}

export interface PointerObservation {
  pointer: NormalizedPointer | null;
  directInteraction: boolean;
}

const MODES: readonly CharacterMode[] = [
  "offline",
  "connecting",
  "needsFolder",
  "ready",
  "working",
  "needsApproval",
  "needsInput",
  "needsAttention",
  "unknown",
  "error",
];
const RENDER_POLICIES: readonly RenderPolicy[] = ["active", "idle", "suspended"];
const AVATARS: readonly CharacterAvatar[] = ["female", "male"];
const SCALES: readonly CharacterScale[] = ["small", "medium", "large"];
const PANEL_SIDES: readonly Exclude<PanelSide, null>[] = ["left", "right"];
const IMPORTANCES: readonly EventImportance[] = [
  "ambient",
  "normal",
  "attention",
  "critical",
];
const COMPLETIONS: readonly TurnCompletion[] = [
  "external",
  "standard",
  "celebrationArms",
  "celebrationSnake",
];
const DECIMAL_ID = /^(?:0|[1-9][0-9]*)$/;
const MAX_UINT64 = 18_446_744_073_709_551_615n;

export function parseCharacterSnapshot(value: unknown): CharacterSnapshot | null {
  if (
    !hasExactKeys(value, [
      "protocolVersion",
      "revision",
      "mode",
      "isStreaming",
      "hasActiveTool",
      "reducedMotion",
      "renderPolicy",
      "avatar",
      "scale",
      "panelSide",
      "dancing",
      "temperament",
    ]) ||
    value.protocolVersion !== 3 ||
    !isDecimalId(value.revision) ||
    !isOneOf(value.mode, MODES) ||
    typeof value.isStreaming !== "boolean" ||
    typeof value.hasActiveTool !== "boolean" ||
    typeof value.reducedMotion !== "boolean" ||
    !isOneOf(value.renderPolicy, RENDER_POLICIES) ||
    !isOneOf(value.avatar, AVATARS) ||
    !isOneOf(value.scale, SCALES) ||
    !(value.panelSide === null || isOneOf(value.panelSide, PANEL_SIDES)) ||
    typeof value.dancing !== "boolean"
  ) {
    return null;
  }
  const temperament = parseTemperament(value.temperament);
  if (temperament === null) {
    return null;
  }

  return {
    protocolVersion: 3,
    revision: BigInt(value.revision),
    mode: value.mode,
    isStreaming: value.isStreaming,
    hasActiveTool: value.hasActiveTool,
    reducedMotion: value.reducedMotion,
    renderPolicy: value.renderPolicy,
    avatar: value.avatar,
    scale: value.scale,
    panelSide: value.panelSide,
    dancing: value.dancing,
    temperament,
  };
}

export function parseCharacterEvent(value: unknown): CharacterEvent | null {
  if (
    !isRecord(value) ||
    value.protocolVersion !== 3 ||
    !isDecimalId(value.sequence) ||
    !isOneOf(value.importance, IMPORTANCES)
  ) {
    return null;
  }

  const base = {
    protocolVersion: 3 as const,
    sequence: BigInt(value.sequence),
    importance: value.importance,
  };
  switch (value.kind) {
    case "turnCompleted":
      if (
        !hasExactKeys(value, [
          "protocolVersion",
          "sequence",
          "importance",
          "kind",
          "completion",
        ]) ||
        !isOneOf(value.completion, COMPLETIONS)
      ) {
        return null;
      }
      return { ...base, kind: value.kind, completion: value.completion };
    case "turnInterrupted":
    case "turnFailed":
    case "requestArrived":
      if (
        !hasExactKeys(value, [
          "protocolVersion",
          "sequence",
          "importance",
          "kind",
        ])
      ) {
        return null;
      }
      return { ...base, kind: value.kind };
    case "explicitCelebration":
      if (
        !hasExactKeys(value, [
          "protocolVersion",
          "sequence",
          "importance",
          "kind",
          "dance",
        ]) ||
        (value.dance !== "arms" && value.dance !== "snake")
      ) {
        return null;
      }
      return { ...base, kind: value.kind, dance: value.dance };
    default:
      return null;
  }
}

function parseTemperament(value: unknown): CharacterTemperament | null {
  if (
    !hasExactKeys(value, [
      "vitality",
      "curiosity",
      "sociability",
      "expressiveness",
      "seed",
    ]) ||
    !isNormalizedCoordinate(value.vitality) ||
    !isNormalizedCoordinate(value.curiosity) ||
    !isNormalizedCoordinate(value.sociability) ||
    !isNormalizedCoordinate(value.expressiveness) ||
    !isDecimalId(value.seed)
  ) {
    return null;
  }
  return {
    vitality: value.vitality,
    curiosity: value.curiosity,
    sociability: value.sociability,
    expressiveness: value.expressiveness,
    seed: BigInt(value.seed),
  };
}

export function parsePointer(value: unknown): NormalizedPointer | null | undefined {
  if (value === null) {
    return null;
  }
  if (
    !hasExactKeys(value, ["x", "y"]) ||
    !isNormalizedCoordinate(value.x) ||
    !isNormalizedCoordinate(value.y)
  ) {
    return undefined;
  }
  return { x: value.x, y: value.y };
}

export function parsePointerObservation(
  value: unknown,
): PointerObservation | undefined {
  if (value === null) {
    return { pointer: null, directInteraction: false };
  }
  const isLegacy = hasExactKeys(value, ["x", "y"]);
  const isEnvelope = hasExactKeys(value, ["x", "y", "directInteraction"]);
  const directInteraction = isEnvelope ? value.directInteraction : false;
  if (
    (!isLegacy && !isEnvelope) ||
    !isNormalizedCoordinate(value.x) ||
    !isNormalizedCoordinate(value.y) ||
    typeof directInteraction !== "boolean"
  ) {
    return undefined;
  }
  return {
    pointer: { x: value.x, y: value.y },
    directInteraction,
  };
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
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

function isDecimalId(value: unknown): value is string {
  return (
    typeof value === "string" &&
    DECIMAL_ID.test(value) &&
    BigInt(value) <= MAX_UINT64
  );
}

function isOneOf<const T extends string>(
  value: unknown,
  values: readonly T[],
): value is T {
  return typeof value === "string" && values.some((candidate) => candidate === value);
}

function isNormalizedCoordinate(value: unknown): value is number {
  return (
    typeof value === "number" &&
    Number.isFinite(value) &&
    value >= 0 &&
    value <= 1
  );
}
