import { describe, expect, it } from "vitest";

import {
  initialBehaviorState,
  reduceBehavior,
} from "./behaviorPolicy";

describe("character behavior policy", () => {
  it("replaces an active reaction and ignores its stale completion", () => {
    const ready = reduceBehavior(initialBehaviorState(), {
      type: "intent",
      base: "ready",
      speaking: false,
    });
    const greeting = reduceBehavior(ready.state, {
      type: "reaction",
      reaction: "greeting",
      sequence: 1,
      reduceMotion: false,
    });
    const rejection = reduceBehavior(greeting.state, {
      type: "reaction",
      reaction: "rejection",
      sequence: 2,
      reduceMotion: false,
    });

    expect(greeting.effect).toEqual({
      motion: "thoughtful_head_nod",
      replace: false,
      sequence: 1,
    });
    expect(rejection.effect).toEqual({
      motion: "thoughtful_head_shake",
      replace: true,
      sequence: 2,
    });
    expect(
      reduceBehavior(rejection.state, {
        type: "reactionCompleted",
        sequence: 1,
      }),
    ).toEqual({ state: rejection.state, effect: null });
  });

  it("interrupts reactions immediately for actionable and error intent", () => {
    const active = reduceBehavior(initialBehaviorState(), {
      type: "reaction",
      reaction: "playfulDanceArms",
      sequence: 1,
      reduceMotion: false,
    });

    for (const base of [
      "waitingForApproval",
      "waitingForInput",
      "error",
    ] as const) {
      const result = reduceBehavior(active.state, {
        type: "intent",
        base,
        speaking: false,
      });
      expect(result.state.activeReaction).toBeNull();
      expect(result.effect).toEqual({
        motion: "standing_idle",
        replace: true,
      });
    }
  });

  it("substitutes restrained motion under Reduce Motion", () => {
    const result = reduceBehavior(initialBehaviorState(), {
      type: "reaction",
      reaction: "playfulDanceSnake",
      sequence: 4,
      reduceMotion: true,
    });

    expect(result.effect).toEqual({
      motion: "thoughtful_head_nod",
      replace: false,
      sequence: 4,
    });
  });

  it("selects the talking loop only while speaking", () => {
    const speaking = reduceBehavior(initialBehaviorState(), {
      type: "intent",
      base: "speaking",
      speaking: true,
    });
    const stopped = reduceBehavior(speaking.state, {
      type: "intent",
      base: "ready",
      speaking: false,
    });

    expect(speaking.effect).toEqual({ motion: "talking", replace: false });
    expect(stopped.effect).toEqual({
      motion: "standing_idle",
      replace: false,
    });
  });
});
