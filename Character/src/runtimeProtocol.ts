export const CHARACTER_PROTOCOL_VERSION = 1 as const;
export const MAX_COMMAND_BYTES = 16 * 1024;
export const MAX_CALLBACK_BYTES = 4 * 1024;
export const MAX_ERROR_MESSAGE_SCALARS = 512;
export const MAX_SAFE_SEQUENCE = Number.MAX_SAFE_INTEGER;

export const CHARACTER_OPERATIONS = [
  "configure",
  "setIntent",
  "react",
  "setAttentionTarget",
  "setVisibility",
  "dispose",
] as const;
export const AVATAR_IDS = ["female", "male"] as const;
export const BASE_STATES = [
  "offline",
  "connecting",
  "ready",
  "working",
  "speaking",
  "waitingForApproval",
  "waitingForInput",
  "error",
] as const;
export const MOODS = [
  "neutral",
  "curious",
  "focused",
  "pleased",
  "concerned",
  "surprised",
] as const;
export const REACTIONS = [
  "greeting",
  "acknowledge",
  "success",
  "rejection",
  "interruption",
  "click",
  "pet",
  "playfulDanceArms",
  "playfulDanceSnake",
] as const;
export const ATTENTION_MODES = ["none", "cursor", "controlsPanel", "speechBubble"] as const;

export type CharacterOperation = (typeof CHARACTER_OPERATIONS)[number];
export type AvatarId = (typeof AVATAR_IDS)[number];
export type BaseState = (typeof BASE_STATES)[number];
export type Mood = (typeof MOODS)[number];
export type Reaction = (typeof REACTIONS)[number];
export type AttentionMode = (typeof ATTENTION_MODES)[number];

export interface ConfigurePayload {
  protocolVersion: 1;
  avatar: AvatarId;
  reduceMotion: boolean;
  maximumPixelRatio: number;
}

export interface IntentPayload {
  protocolVersion: 1;
  base: BaseState;
  mood: Mood;
  speaking: boolean;
  attention: AttentionMode;
}

export interface ReactionPayload {
  protocolVersion: 1;
  reaction: Reaction;
  sequence: number;
}

export interface AttentionTargetPayload {
  protocolVersion: 1;
  x: number;
  y: number;
  active: boolean;
}

export interface VisibilityPayload {
  protocolVersion: 1;
  visible: boolean;
}

export interface DisposePayload {
  protocolVersion: 1;
}

export type CharacterCommand =
  | { operation: "configure"; payload: ConfigurePayload }
  | { operation: "setIntent"; payload: IntentPayload }
  | { operation: "react"; payload: ReactionPayload }
  | { operation: "setAttentionTarget"; payload: AttentionTargetPayload }
  | { operation: "setVisibility"; payload: VisibilityPayload }
  | { operation: "dispose"; payload: DisposePayload };

export interface ReadyCallback {
  type: "ready";
  protocolVersion: 1;
  capabilities: string[];
}

export interface ErrorCallback {
  type: "error";
  protocolVersion: 1;
  code: string;
  message: string;
  recoverable: boolean;
}

export interface MetricsCallback {
  type: "metrics";
  protocolVersion: 1;
  counters: Record<string, number>;
}

export type CharacterCallback = ReadyCallback | ErrorCallback | MetricsCallback;

export class CharacterProtocolError extends Error {
  constructor(message: string) {
    super(message);
    this.name = "CharacterProtocolError";
  }
}

export function validateCharacterCommand(operation: unknown, payload: unknown): CharacterCommand {
  assertSerializedLimit({ operation, payload }, MAX_COMMAND_BYTES, "Command exceeds 16 KiB");
  const validOperation = requireEnum(operation, CHARACTER_OPERATIONS, "operation");
  const object = requireRecord(payload, `${validOperation} payload`);

  switch (validOperation) {
    case "configure":
      requireExactKeys(object, [
        "protocolVersion",
        "avatar",
        "reduceMotion",
        "maximumPixelRatio",
      ]);
      requireVersion(object.protocolVersion);
      return {
        operation: validOperation,
        payload: {
          protocolVersion: CHARACTER_PROTOCOL_VERSION,
          avatar: requireEnum(object.avatar, AVATAR_IDS, "avatar"),
          reduceMotion: requireBoolean(object.reduceMotion, "reduceMotion"),
          maximumPixelRatio: requireFiniteRange(
            object.maximumPixelRatio,
            0.5,
            1.5,
            "maximumPixelRatio",
          ),
        },
      };
    case "setIntent":
      requireExactKeys(object, ["protocolVersion", "base", "mood", "speaking", "attention"]);
      requireVersion(object.protocolVersion);
      return {
        operation: validOperation,
        payload: {
          protocolVersion: CHARACTER_PROTOCOL_VERSION,
          base: requireEnum(object.base, BASE_STATES, "base"),
          mood: requireEnum(object.mood, MOODS, "mood"),
          speaking: requireBoolean(object.speaking, "speaking"),
          attention: requireEnum(object.attention, ATTENTION_MODES, "attention"),
        },
      };
    case "react":
      requireExactKeys(object, ["protocolVersion", "reaction", "sequence"]);
      requireVersion(object.protocolVersion);
      return {
        operation: validOperation,
        payload: {
          protocolVersion: CHARACTER_PROTOCOL_VERSION,
          reaction: requireEnum(object.reaction, REACTIONS, "reaction"),
          sequence: requireSafeInteger(object.sequence, 1, MAX_SAFE_SEQUENCE, "sequence"),
        },
      };
    case "setAttentionTarget":
      requireExactKeys(object, ["protocolVersion", "x", "y", "active"]);
      requireVersion(object.protocolVersion);
      return {
        operation: validOperation,
        payload: {
          protocolVersion: CHARACTER_PROTOCOL_VERSION,
          x: requireFiniteRange(object.x, -1, 1, "x"),
          y: requireFiniteRange(object.y, -1, 1, "y"),
          active: requireBoolean(object.active, "active"),
        },
      };
    case "setVisibility":
      requireExactKeys(object, ["protocolVersion", "visible"]);
      requireVersion(object.protocolVersion);
      return {
        operation: validOperation,
        payload: {
          protocolVersion: CHARACTER_PROTOCOL_VERSION,
          visible: requireBoolean(object.visible, "visible"),
        },
      };
    case "dispose":
      requireExactKeys(object, ["protocolVersion"]);
      requireVersion(object.protocolVersion);
      return { operation: validOperation, payload: { protocolVersion: CHARACTER_PROTOCOL_VERSION } };
  }
}

export function validateCharacterCallback(
  input: unknown,
  options: { allowMetrics?: boolean } = {},
): CharacterCallback {
  assertSerializedLimit(input, MAX_CALLBACK_BYTES, "Callback exceeds 4 KiB");
  const object = requireRecord(input, "callback");
  const type = requireEnum(object.type, ["ready", "error", "metrics"] as const, "callback type");

  switch (type) {
    case "ready": {
      requireExactKeys(object, ["type", "protocolVersion", "capabilities"]);
      requireVersion(object.protocolVersion);
      if (!Array.isArray(object.capabilities)) {
        throw new CharacterProtocolError("capabilities must be an array");
      }
      const capabilities = object.capabilities.map((capability) =>
        requireNonemptyString(capability, "capability"),
      );
      if (new Set(capabilities).size !== capabilities.length) {
        throw new CharacterProtocolError("capabilities must be unique");
      }
      for (const required of CHARACTER_OPERATIONS) {
        if (!capabilities.includes(required)) {
          throw new CharacterProtocolError(`Missing required capability: ${required}`);
        }
      }
      return { type, protocolVersion: CHARACTER_PROTOCOL_VERSION, capabilities };
    }
    case "error": {
      requireExactKeys(object, ["type", "protocolVersion", "code", "message", "recoverable"]);
      requireVersion(object.protocolVersion);
      const message = requireString(object.message, "message");
      if ([...message].length > MAX_ERROR_MESSAGE_SCALARS) {
        throw new CharacterProtocolError("Error message exceeds 512 Unicode scalars");
      }
      return {
        type,
        protocolVersion: CHARACTER_PROTOCOL_VERSION,
        code: requireNonemptyString(object.code, "code"),
        message,
        recoverable: requireBoolean(object.recoverable, "recoverable"),
      };
    }
    case "metrics": {
      if (options.allowMetrics !== true) {
        throw new CharacterProtocolError("Metrics callbacks are available only in Debug builds");
      }
      requireExactKeys(object, ["type", "protocolVersion", "counters"]);
      requireVersion(object.protocolVersion);
      const rawCounters = requireRecord(object.counters, "counters");
      const counters: Record<string, number> = {};
      for (const [name, value] of Object.entries(rawCounters)) {
        requireNonemptyString(name, "counter name");
        counters[name] = requireSafeInteger(value, 0, MAX_SAFE_SEQUENCE, `counter ${name}`);
      }
      return { type, protocolVersion: CHARACTER_PROTOCOL_VERSION, counters };
    }
  }
}

function assertSerializedLimit(value: unknown, maximum: number, message: string): void {
  let serialized: string | undefined;
  try {
    serialized = JSON.stringify(value);
  } catch {
    throw new CharacterProtocolError("Value is not JSON serializable");
  }
  if (serialized === undefined) {
    throw new CharacterProtocolError("Value is not JSON serializable");
  }
  if (new TextEncoder().encode(serialized).byteLength > maximum) {
    throw new CharacterProtocolError(message);
  }
}

function requireRecord(value: unknown, name: string): Record<string, unknown> {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new CharacterProtocolError(`${name} must be an object`);
  }
  return value as Record<string, unknown>;
}

function requireExactKeys(object: Record<string, unknown>, expected: readonly string[]): void {
  const actual = Object.keys(object).sort();
  const required = [...expected].sort();
  if (actual.length !== required.length || actual.some((key, index) => key !== required[index])) {
    throw new CharacterProtocolError("Payload contains missing or unknown fields");
  }
}

function requireVersion(value: unknown): asserts value is 1 {
  if (value !== CHARACTER_PROTOCOL_VERSION) {
    throw new CharacterProtocolError("Unsupported protocol version");
  }
}

function requireEnum<const T extends readonly string[]>(
  value: unknown,
  allowed: T,
  name: string,
): T[number] {
  if (typeof value !== "string" || !allowed.includes(value)) {
    throw new CharacterProtocolError(`Invalid ${name}`);
  }
  return value as T[number];
}

function requireBoolean(value: unknown, name: string): boolean {
  if (typeof value !== "boolean") {
    throw new CharacterProtocolError(`${name} must be boolean`);
  }
  return value;
}

function requireString(value: unknown, name: string): string {
  if (typeof value !== "string") {
    throw new CharacterProtocolError(`${name} must be a string`);
  }
  return value;
}

function requireNonemptyString(value: unknown, name: string): string {
  const string = requireString(value, name);
  if (string.length === 0) {
    throw new CharacterProtocolError(`${name} must not be empty`);
  }
  return string;
}

function requireFiniteRange(value: unknown, minimum: number, maximum: number, name: string): number {
  if (typeof value !== "number" || !Number.isFinite(value) || value < minimum || value > maximum) {
    throw new CharacterProtocolError(`${name} is outside its finite range`);
  }
  return value;
}

function requireSafeInteger(value: unknown, minimum: number, maximum: number, name: string): number {
  if (!Number.isSafeInteger(value) || (value as number) < minimum || (value as number) > maximum) {
    throw new CharacterProtocolError(`${name} must be a bounded safe integer`);
  }
  return value as number;
}
