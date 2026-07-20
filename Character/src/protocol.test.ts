import { describe, expect, it } from "vitest";

import {
  parseCharacterEvent,
  parseCharacterSnapshot,
  parsePointer,
} from "./protocol";

const snapshot = {
  protocolVersion: 3,
  revision: "18446744073709551615",
  contextEpoch: "7",
  mode: "ready",
  isStreaming: false,
  hasActiveTool: false,
  reducedMotion: false,
  renderPolicy: "active",
  avatar: "female",
  scale: "medium",
  panelTarget: { x: 0, y: 1 },
  dancing: true,
} as const;

describe("character protocol", () => {
  it("strictly parses a v3 snapshot and converts canonical integers to bigint", () => {
    expect(parseCharacterSnapshot(snapshot)).toEqual({
      ...snapshot,
      revision: 18446744073709551615n,
      contextEpoch: 7n,
    });
  });

  it("accepts a null panel target", () => {
    expect(parseCharacterSnapshot({ ...snapshot, panelTarget: null })).toMatchObject({
      panelTarget: null,
    });
  });

  it.each([
    ["unknown key", { ...snapshot, taskTitle: "secret" }],
    ["missing key", without(snapshot, "scale")],
    ["missing dancing", without(snapshot, "dancing")],
    ["wrong version", { ...snapshot, protocolVersion: 2 }],
    ["bad revision", { ...snapshot, revision: "01" }],
    ["signed revision", { ...snapshot, revision: "+1" }],
    ["whitespace revision", { ...snapshot, revision: " 1" }],
    ["overflow revision", { ...snapshot, revision: "18446744073709551616" }],
    ["bad context epoch", { ...snapshot, contextEpoch: "01" }],
    ["overflow context epoch", { ...snapshot, contextEpoch: "18446744073709551616" }],
    ["invalid mode", { ...snapshot, mode: "celebrating" }],
    ["invalid policy", { ...snapshot, renderPolicy: "hidden" }],
    ["invalid avatar", { ...snapshot, avatar: "robot" }],
    ["invalid scale", { ...snapshot, scale: "huge" }],
    ["legacy panel side", { ...without(snapshot, "panelTarget"), panelSide: "left" }],
    ["out-of-range panel target", { ...snapshot, panelTarget: { x: -0.01, y: 0.5 } }],
    ["non-finite panel target", { ...snapshot, panelTarget: { x: 0.5, y: Number.NaN } }],
    ["extra panel target key", { ...snapshot, panelTarget: { x: 0.5, y: 0.5, side: "left" } }],
    ["invalid dancing", { ...snapshot, dancing: "yes" }],
    ["non-object", "ready"],
  ])("rejects a snapshot with %s", (_label, value) => {
    expect(parseCharacterSnapshot(value)).toBeNull();
  });

  it.each([
    {
      protocolVersion: 3,
      sequence: "0",
      contextEpoch: "7",
      occurredAtMilliseconds: "18446744073709551615",
      importance: "normal",
      kind: "turnCompleted",
      completion: "external",
    },
    {
      protocolVersion: 3,
      sequence: "1",
      contextEpoch: "7",
      occurredAtMilliseconds: "1000",
      importance: "attention",
      kind: "turnInterrupted",
    },
    {
      protocolVersion: 3,
      sequence: "2",
      contextEpoch: "7",
      occurredAtMilliseconds: "1001",
      importance: "critical",
      kind: "turnFailed",
    },
    {
      protocolVersion: 3,
      sequence: "3",
      contextEpoch: "7",
      occurredAtMilliseconds: "1002",
      importance: "ambient",
      kind: "requestArrived",
    },
    {
      protocolVersion: 3,
      sequence: "18446744073709551615",
      contextEpoch: "7",
      occurredAtMilliseconds: "1003",
      importance: "normal",
      kind: "exceptionalSuccess",
    },
  ])("parses the $kind event variant", (value) => {
    expect(parseCharacterEvent(value)).toEqual({
      ...value,
      sequence: BigInt(value.sequence),
      contextEpoch: BigInt(value.contextEpoch),
      occurredAtMilliseconds: BigInt(value.occurredAtMilliseconds),
    });
  });

  it.each([
    ["unknown key", {
      protocolVersion: 3,
      sequence: "1",
      contextEpoch: "7",
      occurredAtMilliseconds: "1000",
      importance: "normal",
      kind: "requestArrived",
      prompt: "secret",
    }],
    ["missing key", {
      protocolVersion: 3,
      sequence: "1",
      contextEpoch: "7",
      occurredAtMilliseconds: "1000",
      kind: "turnInterrupted",
    }],
    ["bad importance", {
      protocolVersion: 3,
      sequence: "1",
      contextEpoch: "7",
      occurredAtMilliseconds: "1000",
      importance: "urgent",
      kind: "turnInterrupted",
    }],
    ["bad sequence", {
      protocolVersion: 3,
      sequence: "1.0",
      contextEpoch: "7",
      occurredAtMilliseconds: "1000",
      importance: "normal",
      kind: "turnInterrupted",
    }],
    ["overflow sequence", {
      protocolVersion: 3,
      sequence: "18446744073709551616",
      contextEpoch: "7",
      occurredAtMilliseconds: "1000",
      importance: "normal",
      kind: "turnInterrupted",
    }],
    ["bad context epoch", {
      protocolVersion: 3,
      sequence: "1",
      contextEpoch: "+7",
      occurredAtMilliseconds: "1000",
      importance: "normal",
      kind: "turnInterrupted",
    }],
    ["bad occurrence time", {
      protocolVersion: 3,
      sequence: "1",
      contextEpoch: "7",
      occurredAtMilliseconds: "01",
      importance: "normal",
      kind: "turnInterrupted",
    }],
    ["overflow occurrence time", {
      protocolVersion: 3,
      sequence: "1",
      contextEpoch: "7",
      occurredAtMilliseconds: "18446744073709551616",
      importance: "normal",
      kind: "turnInterrupted",
    }],
    ["missing completion", {
      protocolVersion: 3,
      sequence: "1",
      contextEpoch: "7",
      occurredAtMilliseconds: "1000",
      importance: "normal",
      kind: "turnCompleted",
    }],
    ["legacy completion", {
      protocolVersion: 3,
      sequence: "1",
      contextEpoch: "7",
      occurredAtMilliseconds: "1000",
      importance: "normal",
      kind: "turnCompleted",
      completion: "celebrationArms",
    }],
    ["unexpected completion", {
      protocolVersion: 3,
      sequence: "1",
      contextEpoch: "7",
      occurredAtMilliseconds: "1000",
      importance: "normal",
      kind: "turnFailed",
      completion: "standard",
    }],
    ["legacy celebration", {
      protocolVersion: 3,
      sequence: "1",
      contextEpoch: "7",
      occurredAtMilliseconds: "1000",
      importance: "normal",
      kind: "explicitCelebration",
      dance: "arms",
    }],
  ])("rejects an event with %s", (_label, value) => {
    expect(parseCharacterEvent(value)).toBeNull();
  });

  it("accepts null or a finite normalized pointer with direct-interaction intent", () => {
    expect(parsePointer(null)).toBeNull();
    expect(parsePointer({ x: 0, y: 1, directInteraction: false })).toEqual({
      x: 0,
      y: 1,
      directInteraction: false,
    });
    expect(parsePointer({ x: 0.25, y: 0.75, directInteraction: true })).toEqual({
      x: 0.25,
      y: 0.75,
      directInteraction: true,
    });
  });

  it.each([
    { x: -0.01, y: 0.5, directInteraction: false },
    { x: 0.5, y: 1.01, directInteraction: false },
    { x: Number.NaN, y: 0.5, directInteraction: false },
    { x: 0.5, y: Number.POSITIVE_INFINITY, directInteraction: false },
    { x: 0.5, y: 0.5, directInteraction: false, task: "secret" },
    { x: "0.5", y: 0.5, directInteraction: false },
    { x: 0.5, y: 0.5 },
    { x: 0.5, y: 0.5, directInteraction: "yes" },
  ])("rejects a malformed pointer", (value) => {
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
