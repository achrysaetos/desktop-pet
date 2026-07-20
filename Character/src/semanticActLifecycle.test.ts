import { describe, expect, it, vi } from "vitest";

import {
  BehaviorDirector,
  type BehaviorReaction,
  type BehaviorSink,
  type PersistentBehavior,
  type ProceduralBehavior,
  type ReactionLifecyclePhase,
} from "./behaviorDirector";
import { BehaviorTuning } from "./behaviorTuning";
import type { CharacterEvent, CharacterSnapshot } from "./protocol";

describe("BehaviorDirector semantic acts", () => {
  it("runs request notice, actual playback, and settle before completion", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, {
      mode: "needsApproval",
      panelTarget: { x: 0.8, y: 0.2 },
    }));

    expect(harness.director.dispatchEvent(event(1n, "requestArrived"), 10_000)).toBe(true);
    expect(harness.reactions).toEqual([]);

    harness.advance(159);
    expect(harness.reactions).toEqual([]);
    harness.advance(1);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "hand_raising",
    ]);

    harness.lifecycle(0, "started");
    harness.lifecycle(0, "finished");
    expect(harness.completed).toEqual([]);
    harness.advance(799);
    expect(harness.completed).toEqual([]);
    harness.advance(1);
    expect(harness.completed).toEqual([1n]);
  });

  it.each([
    ["turnCompleted", "acknowledging"],
    ["turnFailed", "thoughtful_head_shake"],
    ["exceptionalSuccess", "fist_pump"],
  ] as const)("maps %s to its fixed semantic motion", (kind, motion) => {
    const harness = createHarness();
    harness.director.setSnapshot(compatibleSnapshot(kind));

    expect(harness.director.dispatchEvent(event(1n, kind), 10_000)).toBe(true);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);

    expect(harness.reactions[0]?.reaction.motion).toBe(motion);
  });

  it("settles an interruption quietly without requesting body motion", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));

    expect(harness.director.dispatchEvent(event(1n, "turnInterrupted"), 10_000)).toBe(true);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);
    expect(harness.reactions).toEqual([]);
    harness.advance(BehaviorTuning.director.defaultSettleMilliseconds - 1);
    expect(harness.completed).toEqual([]);
    harness.advance(1);
    expect(harness.completed).toEqual([1n]);
  });

  it("uses the longer completion settle without delaying other terminal acts", () => {
    const completion = createHarness();
    completion.director.setSnapshot(snapshot(1n));
    completion.director.dispatchEvent(event(1n, "turnCompleted"), 10_000);
    completion.advance(BehaviorTuning.director.noticeMilliseconds);
    completion.lifecycle(0, "started");
    completion.lifecycle(0, "finished");
    completion.advance(BehaviorTuning.director.defaultSettleMilliseconds);
    expect(completion.completed).toEqual([]);
    completion.advance(
      BehaviorTuning.director.completionSettleMilliseconds -
        BehaviorTuning.director.defaultSettleMilliseconds,
    );
    expect(completion.completed).toEqual([1n]);

    const failure = createHarness();
    failure.director.setSnapshot(snapshot(1n, { mode: "error" }));
    failure.director.dispatchEvent(event(1n, "turnFailed"), 10_000);
    failure.advance(BehaviorTuning.director.noticeMilliseconds);
    failure.lifecycle(0, "started");
    failure.lifecycle(0, "finished");
    failure.advance(BehaviorTuning.director.defaultSettleMilliseconds);
    expect(failure.completed).toEqual([1n]);
  });

  it("runs notice and settle under reduced motion without body playback", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, {
      mode: "error",
      reducedMotion: true,
    }));

    harness.director.dispatchEvent(event(1n, "turnFailed"), 10_000);
    expect(harness.completed).toEqual([]);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);
    expect(harness.reactions).toEqual([]);
    expect(harness.completed).toEqual([]);
    harness.advance(BehaviorTuning.director.defaultSettleMilliseconds);
    expect(harness.completed).toEqual([1n]);
  });

  it("drops expired or snapshot-incompatible events before notice", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));

    expect(harness.director.dispatchEvent(event(1n, "requestArrived"), 0)).toBe(false);
    expect(harness.director.dispatchEvent(event(2n, "requestArrived"), 10_000)).toBe(false);
    expect(harness.director.dispatchEvent(event(3n, "turnFailed"), 10_000)).toBe(false);
    expect(harness.reactions).toEqual([]);
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it("revalidates expiry and the latest snapshot before requesting motion", () => {
    const expired = createHarness();
    expired.director.setSnapshot(snapshot(1n, { mode: "needsInput" }));
    expect(expired.director.dispatchEvent(
      event(1n, "requestArrived"),
      100,
    )).toBe(true);
    expired.advance(BehaviorTuning.director.noticeMilliseconds);
    expect(expired.reactions).toEqual([]);
    expect(expired.completed).toEqual([]);
    expect(expired.director.hasActiveReaction).toBe(false);

    const incompatible = createHarness();
    incompatible.director.setSnapshot(snapshot(1n, { mode: "needsInput" }));
    incompatible.director.dispatchEvent(event(1n, "requestArrived"), 10_000);
    incompatible.director.setSnapshot(snapshot(2n, { mode: "working" }));
    incompatible.advance(BehaviorTuning.director.noticeMilliseconds);
    expect(incompatible.reactions).toEqual([]);
    expect(incompatible.completed).toEqual([]);
  });

  it.each([
    ["requestArrived", { mode: "ready" }],
    ["turnCompleted", { mode: "ready", isStreaming: true }],
    ["turnCompleted", { mode: "ready", hasActiveTool: true }],
    ["turnInterrupted", { mode: "working" }],
    ["exceptionalSuccess", { mode: "ready", renderPolicy: "suspended" }],
    ["turnFailed", { mode: "error", isStreaming: true }],
    ["turnFailed", { mode: "error", hasActiveTool: true }],
  ] as const)("rejects incompatible %s snapshot facts", (kind, overrides) => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, overrides));

    expect(harness.director.dispatchEvent(event(1n, kind), 10_000)).toBe(false);
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it("handles synchronous and duplicate lifecycle callbacks exactly once", () => {
    const clock = { now: 0, nowMilliseconds: () => clock.now };
    const completed: bigint[] = [];
    const sink: BehaviorSink = {
      applyPersistent: vi.fn(),
      applyProcedural: vi.fn(),
      cancelReaction: vi.fn(),
      playReaction: (_reaction, _generation, lifecycle) => {
        lifecycle("started");
        lifecycle("started");
        lifecycle("finished");
        lifecycle("cancelled");
        lifecycle("finished");
      },
    };
    const director = new BehaviorDirector(
      sink,
      (sequence) => completed.push(sequence),
      undefined,
      clock,
    );
    director.setSnapshot(snapshot(1n));
    director.dispatchEvent(event(1n, "turnCompleted"), 10_000);

    clock.now = BehaviorTuning.director.noticeMilliseconds;
    director.tick(0.16, { blinkWeight: 0, vowelWeight: 0 });
    expect(completed).toEqual([]);
    clock.now += BehaviorTuning.director.completionSettleMilliseconds;
    director.tick(1.2, { blinkWeight: 0, vowelWeight: 0 });
    director.tick(0, { blinkWeight: 0, vowelWeight: 0 });
    expect(completed).toEqual([1n]);
  });

  it("keeps only the strongest newest pending semantic event", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(event(1n, "turnCompleted"), 10_000);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);
    harness.lifecycle(0, "started");

    harness.director.setSnapshot(snapshot(2n, { mode: "needsInput" }));
    expect(harness.director.dispatchEvent(event(2n, "requestArrived"), 10_000)).toBe(true);
    harness.director.setSnapshot(snapshot(3n, { mode: "ready" }));
    expect(harness.director.dispatchEvent(event(3n, "turnCompleted"), 10_000)).toBe(true);
    harness.director.setSnapshot(snapshot(4n, { mode: "error" }));
    expect(harness.director.dispatchEvent(event(4n, "turnFailed"), 10_000)).toBe(true);

    harness.lifecycle(0, "finished");
    harness.advance(BehaviorTuning.director.completionSettleMilliseconds);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "acknowledging",
      "thoughtful_head_shake",
    ]);
  });

  it.each([
    ["turnCompleted", "exceptionalSuccess", "ready", "fist_pump", 3n],
    ["turnFailed", "turnCompleted", "ready", "acknowledging", 3n],
    ["turnCompleted", "turnFailed", "error", "thoughtful_head_shake", 3n],
    ["requestArrived", "turnCompleted", "ready", "acknowledging", 3n],
    ["turnCompleted", "requestArrived", "needsInput", "hand_raising", 3n],
    ["turnFailed", "turnInterrupted", "ready", null, 3n],
    ["turnInterrupted", "turnFailed", "error", "thoughtful_head_shake", 3n],
  ] as const)(
    "coalesces pending %s then %s with native semantic precedence",
    (first, second, mode, expectedMotion, expectedSequence) => {
      const harness = createHarness();
      harness.director.setSnapshot(snapshot(1n));
      harness.director.dispatchEvent(event(1n, "turnCompleted"), 10_000);
      harness.advance(BehaviorTuning.director.noticeMilliseconds);
      harness.lifecycle(0, "started");

      harness.director.setSnapshot(snapshot(2n, { mode: modeForEvent(first) }));
      harness.director.dispatchEvent(event(2n, first), 10_000);
      harness.director.setSnapshot(snapshot(3n, { mode: modeForEvent(second) }));
      harness.director.dispatchEvent(event(3n, second), 10_000);
      harness.director.setSnapshot(snapshot(4n, { mode }));
      harness.lifecycle(0, "finished");
      harness.advance(BehaviorTuning.director.completionSettleMilliseconds);
      harness.advance(BehaviorTuning.director.noticeMilliseconds);

      expect(harness.completed).toEqual([1n]);
      if (expectedMotion === null) {
        expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
          "acknowledging",
        ]);
        harness.advance(BehaviorTuning.director.defaultSettleMilliseconds);
        expect(harness.completed).toEqual([1n, expectedSequence]);
      } else {
        expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
          "acknowledging",
          expectedMotion,
        ]);
      }
    },
  );

  it("protects Hand Raising from terminal preemption for 350 ms after started", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, { mode: "needsInput" }));
    harness.director.dispatchEvent(event(1n, "requestArrived"), 10_000);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);
    harness.lifecycle(0, "started");

    harness.advance(200);
    harness.director.setSnapshot(snapshot(2n, { mode: "error" }));
    harness.director.dispatchEvent(event(2n, "turnFailed"), 10_000);
    expect(harness.cancelReaction).not.toHaveBeenCalled();

    harness.advance(149);
    expect(harness.cancelReaction).not.toHaveBeenCalled();
    harness.advance(1);
    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    harness.advance(BehaviorTuning.director.noticeMilliseconds);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "hand_raising",
      "thoughtful_head_shake",
    ]);
  });

  it("does not let an incompatible terminal cancel Hand Raising", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, { mode: "needsInput" }));
    harness.director.dispatchEvent(event(1n, "requestArrived"), 10_000);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);
    harness.lifecycle(0, "started");
    harness.advance(BehaviorTuning.director.requestProtectedMilliseconds);

    expect(harness.director.dispatchEvent(
      event(2n, "turnFailed"),
      10_000,
    )).toBe(false);
    harness.advance(1);

    expect(harness.cancelReaction).not.toHaveBeenCalled();
    expect(harness.director.hasActiveReaction).toBe(true);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "hand_raising",
    ]);
  });

  it("discards a pending terminal that becomes incompatible before deadline promotion", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, { mode: "needsInput" }));
    harness.director.dispatchEvent(event(1n, "requestArrived"), 10_000);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);
    harness.lifecycle(0, "started");
    harness.advance(100);
    harness.director.setSnapshot(snapshot(2n, { mode: "error" }));
    expect(harness.director.dispatchEvent(event(2n, "turnFailed"), 10_000)).toBe(true);
    harness.director.setSnapshot(snapshot(3n, { mode: "needsInput" }));

    harness.advance(BehaviorTuning.director.requestProtectedMilliseconds - 100);

    expect(harness.cancelReaction).not.toHaveBeenCalled();
    expect(harness.director.hasActiveReaction).toBe(true);
  });

  it("consumes the coalesced terminal when interruption preempts at the protection deadline", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, { mode: "needsInput" }));
    harness.director.dispatchEvent(event(1n, "requestArrived"), 10_000);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);
    harness.lifecycle(0, "started");
    harness.advance(100);
    harness.director.setSnapshot(snapshot(2n));
    expect(harness.director.dispatchEvent(event(2n, "turnCompleted"), 10_000)).toBe(true);
    harness.clock.now += BehaviorTuning.director.requestProtectedMilliseconds - 100;

    expect(harness.director.dispatchEvent(
      event(3n, "turnInterrupted"),
      10_000,
    )).toBe(true);
    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    harness.advance(BehaviorTuning.director.noticeMilliseconds);
    harness.advance(BehaviorTuning.director.defaultSettleMilliseconds);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);

    expect(harness.completed).toEqual([3n]);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "hand_raising",
    ]);
  });

  it("does not let stale or incompatible failure shadow a fresh completion", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(event(1n, "exceptionalSuccess"), 10_000);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);
    harness.lifecycle(0, "started");
    expect(harness.director.dispatchEvent(event(2n, "turnCompleted"), 10_000)).toBe(true);
    expect(harness.director.dispatchEvent(event(3n, "turnFailed"), 10_000)).toBe(false);
    harness.director.setSnapshot(snapshot(2n, { mode: "error" }));
    expect(harness.director.dispatchEvent(
      event(4n, "turnFailed"),
      harness.clock.now - 1,
    )).toBe(false);
    harness.director.setSnapshot(snapshot(3n));

    harness.lifecycle(0, "finished");
    harness.advance(BehaviorTuning.director.defaultSettleMilliseconds);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);

    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "fist_pump",
      "acknowledging",
    ]);
  });

  it("holds a subdued failure expression through settle and restores presentation afterward", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, { mode: "error" }));
    harness.director.dispatchEvent(event(1n, "turnFailed"), 10_000);

    harness.advance(1);
    expect(harness.procedural.at(-1)).toMatchObject({
      expression: "subdued",
      expressionWeight: 1,
    });
    harness.advance(BehaviorTuning.director.noticeMilliseconds - 1);
    harness.lifecycle(0, "started");
    harness.advance(50);
    expect(harness.procedural.at(-1)?.expression).toBe("subdued");
    harness.lifecycle(0, "finished");
    harness.advance(BehaviorTuning.director.defaultSettleMilliseconds - 1);
    expect(harness.procedural.at(-1)?.expression).toBe("subdued");
    harness.advance(1);
    expect(harness.procedural.at(-1)).toMatchObject({
      expression: null,
      expressionWeight: 0,
    });
    expect(harness.persistent.at(-1)).toMatchObject({
      expression: "neutral",
      expressionWeight: 1,
    });
  });

  it("retains the subdued failure expression under reduced motion", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, {
      mode: "error",
      reducedMotion: true,
    }));
    harness.director.dispatchEvent(event(1n, "turnFailed"), 10_000);

    harness.advance(BehaviorTuning.director.noticeMilliseconds);
    expect(harness.reactions).toEqual([]);
    expect(harness.procedural.at(-1)?.expression).toBe("subdued");
    harness.advance(BehaviorTuning.director.defaultSettleMilliseconds);
    expect(harness.procedural.at(-1)?.expression).toBeNull();
  });

  it("ignores stale lifecycle callbacks from a superseded generation", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, { mode: "needsInput" }));
    harness.director.dispatchEvent(event(1n, "requestArrived"), 10_000);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);
    harness.lifecycle(0, "started");
    harness.advance(BehaviorTuning.director.requestProtectedMilliseconds);
    harness.director.setSnapshot(snapshot(2n, { mode: "error" }));
    harness.director.dispatchEvent(event(2n, "turnFailed"), 10_000);
    harness.advance(BehaviorTuning.director.noticeMilliseconds);

    harness.lifecycle(0, "finished");
    harness.lifecycle(1, "started");
    harness.lifecycle(1, "finished");
    harness.advance(BehaviorTuning.director.defaultSettleMilliseconds);

    expect(harness.completed).toEqual([2n]);
  });
});

function createHarness() {
  const clock = { now: 0, nowMilliseconds: () => clock.now };
  const persistent: PersistentBehavior[] = [];
  const procedural: ProceduralBehavior[] = [];
  const reactions: Array<{
    reaction: BehaviorReaction;
    generation: number;
    lifecycle: (phase: ReactionLifecyclePhase) => void;
  }> = [];
  const completed: bigint[] = [];
  const cancelReaction = vi.fn();
  const sink: BehaviorSink = {
    applyPersistent: (behavior) => persistent.push(behavior),
    applyProcedural: (behavior) => procedural.push(behavior),
    cancelReaction,
    playReaction: (reaction, generation, lifecycle) => {
      reactions.push({ reaction, generation, lifecycle });
    },
  };
  const director = new BehaviorDirector(
    sink,
    (sequence) => completed.push(sequence),
    undefined,
    clock,
  );
  const advance = (milliseconds: number) => {
    clock.now += milliseconds;
    director.tick(milliseconds / 1_000, { blinkWeight: 0, vowelWeight: 0 });
  };
  return {
    advance,
    cancelReaction,
    clock,
    completed,
    director,
    lifecycle: (index: number, phase: ReactionLifecyclePhase) => {
      reactions[index]?.lifecycle(phase);
    },
    persistent,
    procedural,
    reactions,
  };
}

function compatibleSnapshot(
  kind: "turnCompleted" | "turnFailed" | "exceptionalSuccess",
): CharacterSnapshot {
  return snapshot(1n, { mode: kind === "turnFailed" ? "error" : "ready" });
}

function snapshot(
  revision: bigint,
  overrides: Partial<CharacterSnapshot> = {},
): CharacterSnapshot {
  return {
    protocolVersion: 3,
    revision,
    contextEpoch: 0n,
    mode: "ready",
    isStreaming: false,
    hasActiveTool: false,
    reducedMotion: false,
    renderPolicy: "active",
    avatar: "female",
    scale: "medium",
    panelTarget: null,
    dancing: false,
    ...overrides,
  };
}

function event(
  sequence: bigint,
  kind:
    | "requestArrived"
    | "turnCompleted"
    | "turnFailed"
    | "turnInterrupted"
    | "exceptionalSuccess",
): CharacterEvent {
  const common = {
    protocolVersion: 3 as const,
    sequence,
    contextEpoch: 0n,
    occurredAtMilliseconds: 1_000n,
    importance: kind === "turnFailed" ? "critical" as const : "normal" as const,
  };
  return kind === "turnCompleted"
    ? { ...common, kind, completion: "standard" }
    : { ...common, kind };
}

function modeForEvent(
  kind:
    | "requestArrived"
    | "turnCompleted"
    | "turnFailed"
    | "turnInterrupted"
    | "exceptionalSuccess",
): CharacterSnapshot["mode"] {
  if (kind === "requestArrived") {
    return "needsInput";
  }
  return kind === "turnFailed" ? "error" : "ready";
}
