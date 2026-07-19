import { describe, expect, it } from "vitest";

import {
  parseCharacterEvent,
  parseCharacterSnapshot,
  parsePointer,
} from "./protocol";

const snapshot = {
  protocolVersion: 2,
  revision: "18446744073709551615",
  mode: "ready",
  isStreaming: false,
  hasActiveTool: false,
  reducedMotion: false,
  renderPolicy: "active",
  avatar: "female",
  scale: "medium",
  panelSide: null,
  dancing: true,
} as const;

describe("character protocol", () => {
  it("strictly parses a snapshot and converts its revision to bigint", () => {
    expect(parseCharacterSnapshot(snapshot)).toEqual({
      ...snapshot,
      revision: 18446744073709551615n,
    });
  });

  it.each([
    ["unknown key", { ...snapshot, taskTitle: "secret" }],
    ["missing key", without(snapshot, "scale")],
    ["missing dancing", without(snapshot, "dancing")],
    ["wrong version", { ...snapshot, protocolVersion: 1 }],
    ["bad revision", { ...snapshot, revision: "01" }],
    ["signed revision", { ...snapshot, revision: "+1" }],
    ["whitespace revision", { ...snapshot, revision: " 1" }],
    ["overflow revision", { ...snapshot, revision: "18446744073709551616" }],
    ["invalid mode", { ...snapshot, mode: "celebrating" }],
    ["invalid policy", { ...snapshot, renderPolicy: "hidden" }],
    ["invalid avatar", { ...snapshot, avatar: "robot" }],
    ["invalid scale", { ...snapshot, scale: "huge" }],
    ["invalid panel side", { ...snapshot, panelSide: "top" }],
    ["invalid dancing", { ...snapshot, dancing: "yes" }],
    ["non-object", "ready"],
  ])("rejects a snapshot with %s", (_label, value) => {
    expect(parseCharacterSnapshot(value)).toBeNull();
  });

  it.each([
    {
      protocolVersion: 2,
      sequence: "0",
      importance: "normal",
      kind: "turnCompleted",
      completion: "external",
    },
    {
      protocolVersion: 2,
      sequence: "1",
      importance: "attention",
      kind: "turnInterrupted",
    },
    {
      protocolVersion: 2,
      sequence: "2",
      importance: "critical",
      kind: "turnFailed",
    },
    {
      protocolVersion: 2,
      sequence: "3",
      importance: "ambient",
      kind: "requestArrived",
    },
    {
      protocolVersion: 2,
      sequence: "18446744073709551615",
      importance: "normal",
      kind: "explicitCelebration",
      dance: "snake",
    },
  ])("parses the $kind event variant", (value) => {
    expect(parseCharacterEvent(value)).toEqual({
      ...value,
      sequence: BigInt(value.sequence),
    });
  });

  it.each([
    ["unknown key", {
      protocolVersion: 2,
      sequence: "1",
      importance: "normal",
      kind: "requestArrived",
      prompt: "secret",
    }],
    ["missing key", {
      protocolVersion: 2,
      sequence: "1",
      kind: "turnInterrupted",
    }],
    ["bad importance", {
      protocolVersion: 2,
      sequence: "1",
      importance: "urgent",
      kind: "turnInterrupted",
    }],
    ["bad sequence", {
      protocolVersion: 2,
      sequence: "1.0",
      importance: "normal",
      kind: "turnInterrupted",
    }],
    ["overflow sequence", {
      protocolVersion: 2,
      sequence: "18446744073709551616",
      importance: "normal",
      kind: "turnInterrupted",
    }],
    ["missing completion", {
      protocolVersion: 2,
      sequence: "1",
      importance: "normal",
      kind: "turnCompleted",
    }],
    ["unexpected completion", {
      protocolVersion: 2,
      sequence: "1",
      importance: "normal",
      kind: "turnFailed",
      completion: "standard",
    }],
    ["bad dance", {
      protocolVersion: 2,
      sequence: "1",
      importance: "normal",
      kind: "explicitCelebration",
      dance: "spin",
    }],
  ])("rejects an event with %s", (_label, value) => {
    expect(parseCharacterEvent(value)).toBeNull();
  });

  it("accepts null or a finite normalized pointer", () => {
    expect(parsePointer(null)).toBeNull();
    expect(parsePointer({ x: 0, y: 1 })).toEqual({ x: 0, y: 1 });
    expect(parsePointer({ x: 0.25, y: 0.75 })).toEqual({ x: 0.25, y: 0.75 });
  });

  it.each([
    { x: -0.01, y: 0.5 },
    { x: 0.5, y: 1.01 },
    { x: Number.NaN, y: 0.5 },
    { x: 0.5, y: Number.POSITIVE_INFINITY },
    { x: 0.5, y: 0.5, task: "secret" },
    { x: "0.5", y: 0.5 },
  ])("rejects malformed pointer $x,$y", (value) => {
    expect(parsePointer(value)).toBeUndefined();
  });
});

function without<T extends Record<string, unknown>, K extends keyof T>(
  value: T,
  key: K,
): Omit<T, K> {
  const copy = { ...value };
  delete copy[key];
  return copy;
}
