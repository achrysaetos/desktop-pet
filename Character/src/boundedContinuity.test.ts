import { describe, expect, it, vi } from "vitest";

import {
  BehaviorDirector,
  type BehaviorReaction,
  type BehaviorSink,
  type PersistentBehavior,
  type ProceduralBehavior,
  type ReactionLifecyclePhase,
} from "./behaviorDirector";
import {
  BehaviorTuning,
  type DirectorTuning,
} from "./behaviorTuning";
import type { CharacterEvent, CharacterSnapshot } from "./protocol";

const FAST_TUNING: DirectorTuning = {
  ...BehaviorTuning.director,
  longWorkMilliseconds: 100,
  quietThresholdMinimumMilliseconds: 1_000,
  quietThresholdMaximumMilliseconds: 1_000,
};

describe("bounded continuity", () => {
  it("uses the locked long-work, quiet-cycle, pointer, and playback timings", () => {
    expect(BehaviorTuning.director).toMatchObject({
      longWorkMilliseconds: 25_000,
      quietThresholdMinimumMilliseconds: 240_000,
      quietThresholdMaximumMilliseconds: 360_000,
    });
    expect(BehaviorTuning.attention).toMatchObject({
      pointerHoldMilliseconds: 800,
      pointerExitGraceMilliseconds: 350,
      pointerCooldownMilliseconds: 12_000,
    });
    expect(BehaviorTuning.playback.crossfadeMilliseconds).toBe(250);
  });

  it("holds passive pointer attention for a fixed duration without movement refresh", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));

    harness.director.setPointer({ x: 0.2, y: 0.3, directInteraction: false });
    harness.tick();
    expect(harness.attention()).toEqual({
      category: "pointer",
      target: { x: 0.2, y: 0.3 },
    });

    harness.advance(700);
    harness.director.setPointer({ x: 0.8, y: 0.7, directInteraction: false });
    harness.advance(99);
    expect(harness.attention()).toEqual({
      category: "pointer",
      target: { x: 0.8, y: 0.7 },
    });

    harness.advance(1);
    expect(harness.attention()?.category).toBe("neutral");
    harness.director.setPointer(null);
    harness.director.setPointer({ x: 0.1, y: 0.1, directInteraction: false });
    harness.tick();
    expect(harness.attention()?.category).toBe("neutral");
  });

  it("applies exit grace and lets direct interaction bypass cooldown and semantic gaze", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));
    harness.director.setPointer({ x: 0.2, y: 0.3, directInteraction: false });
    harness.advance(100);
    harness.director.setPointer(null);

    harness.advance(349);
    expect(harness.attention()?.category).toBe("pointer");
    harness.advance(1);
    expect(harness.attention()?.category).toBe("neutral");

    harness.director.setSnapshot(snapshot(2n, { mode: "needsInput" }));
    harness.director.dispatchEvent(event(1n, "requestArrived"));
    harness.director.setPointer({ x: 0.9, y: 0.1, directInteraction: true });
    harness.tick();
    expect(harness.attention()).toEqual({
      category: "pointer",
      target: { x: 0.9, y: 0.1 },
    });
  });

  it("caps exit grace at the original hold and never downgrades a direct hold", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, { mode: "needsInput" }));
    harness.director.dispatchEvent(event(1n, "requestArrived"));
    harness.director.setPointer({ x: 0.1, y: 0.2, directInteraction: true });
    harness.advance(700);
    harness.director.setPointer(null);
    harness.advance(50);
    harness.director.setPointer({ x: 0.7, y: 0.8, directInteraction: false });
    harness.tick();
    expect(harness.attention()).toEqual({
      category: "pointer",
      target: { x: 0.7, y: 0.8 },
    });

    harness.advance(50);
    expect(harness.attention()?.category).toBe("user");
  });

  it("starts cooldown at scheduled release and requires a new passive entry", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));
    harness.director.setPointer({ x: 0.1, y: 0.2, directInteraction: false });
    harness.elapse(1_000);
    harness.tick();
    expect(harness.attention()?.category).toBe("neutral");

    harness.director.setPointer(null);
    harness.elapse(11_799);
    harness.director.setPointer({ x: 0.3, y: 0.4, directInteraction: false });
    harness.tick();
    expect(harness.attention()?.category).toBe("neutral");
    harness.advance(1);
    expect(harness.attention()?.category).toBe("neutral");

    harness.director.setPointer(null);
    harness.director.setPointer({ x: 0.4, y: 0.5, directInteraction: false });
    harness.tick();
    expect(harness.attention()?.category).toBe("pointer");
  });

  it("does not queue passive pointer attention behind a semantic act", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, { mode: "needsInput" }));
    harness.director.dispatchEvent(event(1n, "requestArrived"));
    harness.director.setPointer({ x: 0.2, y: 0.3, directInteraction: false });
    harness.tick();
    expect(harness.attention()?.category).toBe("user");

    harness.advance(160);
    harness.lifecycle(0, "started");
    harness.lifecycle(0, "finished");
    harness.advance(800);
    harness.tick();
    expect(harness.attention()?.category).toBe("user");
  });

  it("keeps bounded passive gaze available under reduced motion", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, { reducedMotion: true }));
    harness.director.setPointer({ x: 0.25, y: 0.75, directInteraction: false });
    harness.tick();
    expect(harness.attention()).toEqual({
      category: "pointer",
      target: { x: 0.25, y: 0.75 },
    });
    expect(harness.motions()).toEqual([]);
  });

  it("plays Thinking once after continuous non-streaming work", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, { mode: "working" }));

    harness.advance(99);
    expect(harness.motions()).toEqual([]);
    harness.advance(1);
    expect(harness.motions()).toEqual([]);
    expect(harness.director.hasActiveReaction).toBe(true);
    harness.advance(160);
    expect(harness.motions()).toEqual(["thinking"]);
    harness.lifecycle(0, "started");
    harness.lifecycle(0, "finished");
    harness.advance(10_000);
    expect(harness.motions()).toEqual(["thinking"]);

    harness.director.setSnapshot(snapshot(2n, {
      mode: "working",
      isStreaming: true,
    }));
    harness.director.setSnapshot(snapshot(3n, { mode: "working" }));
    harness.advance(100);
    harness.advance(160);
    expect(harness.motions()).toEqual(["thinking", "thinking"]);
  });

  it("skips Thinking for the interval when a full-body act owns the threshold", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(completion(1n));
    harness.advance(160);
    harness.lifecycle(0, "started");
    harness.director.setSnapshot(snapshot(2n, { mode: "working" }));

    harness.advance(100);
    harness.lifecycle(0, "finished");
    harness.advance(1_200);
    harness.advance(10_000);
    expect(harness.motions()).toEqual(["acknowledging"]);
  });

  it("marks work attempted when the threshold passes between rendered frames", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(completion(1n));
    harness.advance(160);
    harness.lifecycle(0, "started");
    harness.director.setSnapshot(snapshot(2n, { mode: "working" }));

    harness.elapse(100);
    harness.lifecycle(0, "finished");
    harness.advance(1_200);
    harness.advance(10_000);
    expect(harness.motions()).toEqual(["acknowledging"]);
  });

  it("accumulates restlessness by elapsed eligible time independent of cadence", () => {
    const coarse = createHarness();
    const fine = createHarness();
    coarse.director.setSnapshot(snapshot(1n));
    fine.director.setSnapshot(snapshot(1n));

    coarse.advance(1_000);
    for (let index = 0; index < 10; index += 1) {
      fine.advance(100);
    }

    expect(coarse.motions()).toEqual([]);
    expect(fine.motions()).toEqual([]);
    coarse.advance(160);
    fine.advance(160);

    expect(coarse.motions()).toEqual(["weight_shift"]);
    expect(fine.motions()).toEqual(["weight_shift"]);
  });

  it("resets and resamples only when Weight Shift actually starts", () => {
    const random = vi.fn()
      .mockReturnValueOnce(0)
      .mockReturnValueOnce(1);
    const harness = createHarness({
      random,
      tuning: {
        ...FAST_TUNING,
        quietThresholdMaximumMilliseconds: 2_000,
      },
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.advance(1_000);
    harness.advance(160);
    expect(harness.motions()).toEqual(["weight_shift"]);
    expect(random).toHaveBeenCalledTimes(1);

    harness.lifecycle(0, "started");
    expect(random).toHaveBeenCalledTimes(2);
    harness.lifecycle(0, "finished");
    expect(harness.director.hasActiveReaction).toBe(true);
    harness.advance(799);
    expect(harness.director.hasActiveReaction).toBe(true);
    harness.advance(1);
    expect(harness.director.hasActiveReaction).toBe(false);
    expect(harness.completed).toEqual([]);
    harness.advance(1_999);
    expect(harness.motions()).toEqual(["weight_shift"]);
    harness.advance(1);
    harness.advance(160);
    expect(harness.motions()).toEqual(["weight_shift", "weight_shift"]);
  });

  it("lets semantic work preempt an autonomous opportunity without stale callbacks", () => {
    const random = vi.fn(() => 0);
    const harness = createHarness({ random });
    harness.director.setSnapshot(snapshot(1n));
    harness.advance(1_000);
    expect(harness.director.hasActiveReaction).toBe(true);

    harness.director.dispatchEvent({
      ...event(1n, "requestArrived"),
      kind: "turnInterrupted",
    });
    harness.advance(160);
    expect(harness.motions()).toEqual([]);
    harness.advance(800);
    expect(harness.completed).toEqual([1n]);
    expect(harness.director.hasActiveReaction).toBe(true);
    harness.advance(160);
    expect(harness.motions()).toEqual(["weight_shift"]);
    const stale = harness.reactions[0]?.lifecycle;
    harness.lifecycle(0, "started");
    const samplesAfterStart = random.mock.calls.length;
    harness.lifecycle(0, "started");
    stale?.("cancelled");
    expect(random).toHaveBeenCalledTimes(samplesAfterStart);
  });

  it("cancels Thinking when continuous work ends and does not retry the interval", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, { mode: "working" }));
    harness.advance(100);
    expect(harness.director.hasActiveReaction).toBe(true);

    harness.director.setSnapshot(snapshot(2n, {
      mode: "working",
      isStreaming: true,
    }));
    expect(harness.director.hasActiveReaction).toBe(false);
    harness.director.setSnapshot(snapshot(3n, { mode: "working" }));
    harness.advance(100);
    harness.advance(160);
    expect(harness.motions()).toEqual(["thinking"]);
  });

  it("backs a pre-start Weight Shift cancellation off to 0.75", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));
    harness.advance(1_000);
    harness.advance(160);
    harness.lifecycle(0, "cancelled");

    harness.advance(249);
    expect(harness.motions()).toEqual(["weight_shift"]);
    harness.advance(1);
    harness.advance(160);
    expect(harness.motions()).toEqual(["weight_shift", "weight_shift"]);
  });

  it("cancels an ineligible Weight Shift and preserves notice-phase continuity", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));
    harness.advance(1_000);
    expect(harness.director.hasActiveReaction).toBe(true);

    harness.director.setPointer({ x: 0.2, y: 0.3, directInteraction: false });
    expect(harness.director.hasActiveReaction).toBe(false);
    harness.advance(800);
    expect(harness.director.hasActiveReaction).toBe(true);
    harness.advance(160);
    expect(harness.motions()).toEqual(["weight_shift"]);
  });

  it("cancels a started Weight Shift when ready eligibility is lost", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));
    harness.advance(1_000);
    harness.advance(160);
    harness.lifecycle(0, "started");

    harness.director.setSnapshot(snapshot(2n, { mode: "working" }));
    expect(harness.director.hasActiveReaction).toBe(false);
    expect(harness.cancelReaction).toHaveBeenCalled();
    harness.lifecycle(0, "finished");
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it("keeps a started Weight Shift while passive or direct pointer gaze coexists", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));
    harness.advance(1_000);
    harness.advance(160);
    harness.lifecycle(0, "started");

    harness.director.setPointer({ x: 0.2, y: 0.3, directInteraction: false });
    expect(harness.director.hasActiveReaction).toBe(true);
    harness.director.setPointer({ x: 0.8, y: 0.7, directInteraction: true });
    harness.tick();
    expect(harness.director.hasActiveReaction).toBe(true);
    expect(harness.attention()).toEqual({
      category: "pointer",
      target: { x: 0.8, y: 0.7 },
    });
    expect(harness.cancelReaction).not.toHaveBeenCalled();

    harness.lifecycle(0, "finished");
    harness.advance(800);
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it("preserves restlessness and its sample when context changes during notice", () => {
    const random = vi.fn(() => 0);
    const harness = createHarness({ random });
    harness.director.setSnapshot(snapshot(1n));
    harness.advance(1_000);
    expect(random).toHaveBeenCalledTimes(1);

    harness.director.setSnapshot(snapshot(0n, { contextEpoch: 1n }));
    harness.tick();
    expect(harness.director.hasActiveReaction).toBe(true);
    expect(random).toHaveBeenCalledTimes(1);
    harness.advance(160);
    expect(harness.motions()).toEqual(["weight_shift"]);
  });

  it("subtracts 0.6 only when a deliberate non-dance motion starts", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));
    harness.advance(800);
    harness.director.setSnapshot(snapshot(2n, { mode: "error" }));
    harness.director.dispatchEvent(event(1n, "turnFailed"));
    harness.advance(160);
    harness.lifecycle(0, "started");
    harness.lifecycle(0, "finished");
    harness.advance(800);
    harness.director.setSnapshot(snapshot(3n));

    harness.advance(799);
    expect(harness.motions()).toEqual(["thoughtful_head_shake"]);
    harness.advance(1);
    harness.advance(160);
    expect(harness.motions()).toEqual([
      "thoughtful_head_shake",
      "weight_shift",
    ]);
  });

  it("accrues the same quiet time across delayed semantic settle ticks", () => {
    const coarse = createHarness();
    const fine = createHarness();
    for (const harness of [coarse, fine]) {
      harness.director.setSnapshot(snapshot(1n));
      harness.director.dispatchEvent(completion(1n));
      harness.advance(160);
      harness.lifecycle(0, "started");
      harness.lifecycle(0, "finished");
    }

    coarse.advance(2_200);
    fine.advance(1_200);
    fine.advance(1_000);
    expect(coarse.director.hasActiveReaction).toBe(true);
    expect(fine.director.hasActiveReaction).toBe(true);
    coarse.advance(160);
    fine.advance(160);
    expect(coarse.motions()).toEqual(["acknowledging", "weight_shift"]);
    expect(fine.motions()).toEqual(["acknowledging", "weight_shift"]);
  });

  it("accrues the same quiet time across delayed autonomous settle ticks", () => {
    const coarse = createHarness();
    const fine = createHarness();
    for (const harness of [coarse, fine]) {
      harness.director.setSnapshot(snapshot(1n));
      harness.advance(1_000);
      harness.advance(160);
      harness.lifecycle(0, "started");
      harness.lifecycle(0, "finished");
    }

    coarse.advance(1_800);
    fine.advance(800);
    fine.advance(1_000);
    expect(coarse.director.hasActiveReaction).toBe(true);
    expect(fine.director.hasActiveReaction).toBe(true);
  });

  it("pauses continuity across suspension and preserves it across context changes", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n));
    harness.advance(500);
    harness.director.setPointer({ x: 0.2, y: 0.3, directInteraction: true });
    harness.director.suspend();
    harness.elapse(10_000);
    harness.director.resume();
    harness.director.setSnapshot(snapshot(0n, { contextEpoch: 1n }));
    harness.tick();
    expect(harness.attention()?.category).toBe("neutral");

    harness.advance(499);
    expect(harness.motions()).toEqual([]);
    harness.advance(1);
    harness.advance(160);
    expect(harness.motions()).toEqual(["weight_shift"]);
  });

  it("preserves the sampled quiet threshold across context replacement", () => {
    const random = vi.fn()
      .mockReturnValueOnce(0.5)
      .mockReturnValueOnce(1);
    const harness = createHarness({
      random,
      tuning: {
        ...FAST_TUNING,
        quietThresholdMaximumMilliseconds: 2_000,
      },
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.advance(500);
    expect(random).toHaveBeenCalledTimes(1);

    harness.director.setSnapshot(snapshot(0n, { contextEpoch: 1n }));
    expect(random).toHaveBeenCalledTimes(1);
    harness.advance(1_000);
    harness.advance(160);
    expect(harness.motions()).toEqual(["weight_shift"]);
    expect(random).toHaveBeenCalledTimes(1);
    harness.lifecycle(0, "started");
    expect(random).toHaveBeenCalledTimes(2);
  });

  it("accumulates autonomous readiness only without streaming or an active tool", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, { hasActiveTool: true }));
    harness.advance(10_000);
    harness.director.setSnapshot(snapshot(2n, { isStreaming: true }));
    harness.advance(10_000);
    expect(harness.motions()).toEqual([]);

    harness.director.setSnapshot(snapshot(3n));
    harness.advance(1_000);
    harness.advance(160);
    expect(harness.motions()).toEqual(["weight_shift"]);
  });

  it("keeps the reserved dancing bit playback-inert", () => {
    const harness = createHarness();
    harness.director.setSnapshot(snapshot(1n, { dancing: true }));
    harness.advance(10_000);
    harness.advance(160);
    expect(harness.motions()).toEqual(["weight_shift"]);
    expect(harness.motions()).not.toContain("dance");
  });
});

function createHarness(options: {
  random?: () => number;
  tuning?: DirectorTuning;
} = {}) {
  const persistent: PersistentBehavior[] = [];
  const procedural: ProceduralBehavior[] = [];
  const completed: bigint[] = [];
  const reactions: Array<{
    reaction: BehaviorReaction;
    generation: number;
    lifecycle: (phase: ReactionLifecyclePhase) => void;
  }> = [];
  const cancelReaction = vi.fn();
  const sink: BehaviorSink = {
    applyPersistent: (behavior) => persistent.push(behavior),
    applyProcedural: (behavior) => procedural.push(behavior),
    cancelReaction,
    playReaction: (reaction, generation, lifecycle) => {
      reactions.push({ reaction, generation, lifecycle });
    },
  };
  const clock = { now: 0, nowMilliseconds: () => clock.now };
  const director = new BehaviorDirector(
    sink,
    (sequence) => completed.push(sequence),
    undefined,
    clock,
    options.tuning ?? FAST_TUNING,
    options.random ?? (() => 0),
  );
  const tick = () => director.tick(0, { blinkWeight: 0, vowelWeight: 0 });
  return {
    attention: () => procedural.at(-1)?.attention,
    advance: (milliseconds: number) => {
      clock.now += milliseconds;
      director.tick(milliseconds / 1_000, { blinkWeight: 0, vowelWeight: 0 });
    },
    cancelReaction,
    completed,
    director,
    elapse: (milliseconds: number) => {
      clock.now += milliseconds;
    },
    lifecycle: (index: number, phase: ReactionLifecyclePhase) => {
      reactions[index]?.lifecycle(phase);
    },
    motions: () => reactions.map(({ reaction }) => reaction.motion),
    persistent,
    procedural,
    reactions,
    tick,
  };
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
  kind: "requestArrived" | "turnFailed",
): CharacterEvent {
  return {
    protocolVersion: 3,
    sequence,
    contextEpoch: 0n,
    occurredAtMilliseconds: 0n,
    importance: "normal",
    kind,
  };
}

function completion(sequence: bigint): CharacterEvent {
  return {
    protocolVersion: 3,
    sequence,
    contextEpoch: 0n,
    occurredAtMilliseconds: 0n,
    importance: "normal",
    kind: "turnCompleted",
    completion: "standard",
  };
}
