import { describe, expect, it } from "vitest";

import invalidFixtures from "../../Shared/CharacterBridgeFixtures/v1/invalid.json";
import validFixtures from "../../Shared/CharacterBridgeFixtures/v1/valid.json";
import {
  ATTENTION_MODES,
  BASE_STATES,
  CHARACTER_OPERATIONS,
  MOODS,
  REACTIONS,
  validateCharacterCallback,
  validateCharacterCommand,
} from "./runtimeProtocol";

describe("character protocol v1", () => {
  it("freezes the semantic vocabulary", () => {
    expect(CHARACTER_OPERATIONS).toEqual([
      "configure",
      "setIntent",
      "react",
      "setAttentionTarget",
      "setVisibility",
      "dispose",
    ]);
    expect(BASE_STATES).toEqual([
      "offline",
      "connecting",
      "ready",
      "working",
      "speaking",
      "waitingForApproval",
      "waitingForInput",
      "error",
    ]);
    expect(MOODS).toEqual([
      "neutral",
      "curious",
      "focused",
      "pleased",
      "concerned",
      "surprised",
    ]);
    expect(REACTIONS).toEqual([
      "greeting",
      "acknowledge",
      "success",
      "rejection",
      "interruption",
      "click",
      "pet",
      "playfulDanceArms",
      "playfulDanceSnake",
    ]);
    expect(ATTENTION_MODES).toEqual(["none", "cursor", "controlsPanel", "speechBubble"]);
  });

  it("accepts every shared valid command and callback", () => {
    for (const fixture of validFixtures.commands) {
      expect(() => validateCharacterCommand(fixture.operation, fixture.payload), fixture.name).not.toThrow();
    }
    for (const fixture of validFixtures.callbacks) {
      expect(
        () => validateCharacterCallback(fixture.payload, { allowMetrics: fixture.allowMetrics }),
        fixture.name,
      ).not.toThrow();
    }
  });

  it("returns validated typed values without coercion", () => {
    expect(
      validateCharacterCommand("configure", {
        protocolVersion: 1,
        avatar: "male",
        reduceMotion: true,
        maximumPixelRatio: 0.75,
      }),
    ).toEqual({
      operation: "configure",
      payload: {
        protocolVersion: 1,
        avatar: "male",
        reduceMotion: true,
        maximumPixelRatio: 0.75,
      },
    });
  });

  it("rejects every shared invalid command and callback", () => {
    for (const fixture of invalidFixtures.commands) {
      expect(() => validateCharacterCommand(fixture.operation, fixture.payload), fixture.name).toThrow();
    }
    for (const fixture of invalidFixtures.callbacks) {
      expect(
        () => validateCharacterCallback(fixture.payload, { allowMetrics: fixture.allowMetrics }),
        fixture.name,
      ).toThrow();
    }
  });

  it("enforces serialized command and callback limits before field validation", () => {
    expect(() =>
      validateCharacterCommand("dispose", {
        protocolVersion: 1,
        padding: "x".repeat(16 * 1024),
      }),
    ).toThrow(/16 KiB/);

    expect(() =>
      validateCharacterCallback({
        type: "ready",
        protocolVersion: 1,
        capabilities: [],
        padding: "x".repeat(4 * 1024),
      }),
    ).toThrow(/4 KiB/);
  });

  it("counts Unicode scalars for visible errors and keeps metrics Debug-only", () => {
    const error = {
      type: "error",
      protocolVersion: 1,
      code: "test",
      message: "😀".repeat(512),
      recoverable: true,
    };
    expect(() => validateCharacterCallback(error)).not.toThrow();
    expect(() => validateCharacterCallback({ ...error, message: `${error.message}😀` })).toThrow(
      /512 Unicode scalars/,
    );

    const metrics = validFixtures.callbacks.find((fixture) => fixture.payload.type === "metrics");
    expect(metrics).toBeDefined();
    expect(() => validateCharacterCallback(metrics?.payload)).toThrow(/Debug/);
  });
});
