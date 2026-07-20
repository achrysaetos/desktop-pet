import { describe, expect, it, vi } from "vitest";

import {
  BehaviorDirector,
  type BehaviorReaction,
  type BehaviorSink,
  type PersistentBehavior,
  type ProceduralBehavior,
  type ReactionLifecyclePhase,
} from "./behaviorDirector";
import type { CharacterEvent, CharacterSnapshot } from "./protocol";
import {
  VrmBehaviorApplicator,
  type BehaviorMotionPort,
} from "./vrmBehaviorApplicator";

describe("BehaviorDirector", () => {
  it.each([
    ["offline", false, "subdued", "neutral", "breathing_idle", false, 1],
    ["connecting", false, "searching", "neutral", "breathing_idle", false, 1],
    ["needsFolder", false, "neutral", "user", "breathing_idle", false, 1],
    ["ready", false, "neutral", "neutral", "breathing_idle", false, 1],
    ["unknown", false, "neutral", "neutral", "breathing_idle", false, 1],
    ["working", false, "focused", "work", "breathing_idle", true, 1],
    ["working", true, "focused", "work", "breathing_idle", false, 1],
    ["needsApproval", false, "surprised", "user", "breathing_idle", false, 1],
    ["needsAttention", false, "surprised", "user", "breathing_idle", false, 1],
    ["needsInput", false, "surprised", "user", "breathing_idle", false, 1],
    ["error", false, "neutral", "neutral", "breathing_idle", false, 1],
  ] as const)(
    "maps %s streaming=%s to persistent behavior",
    (mode, isStreaming, expression, category, motion, placeholder, expressionWeight) => {
      const harness = createHarness();

      expect(harness.director.setSnapshot(makeSnapshot(1n, { mode, isStreaming }))).toBe(true);

      expect(harness.persistent.at(-1)).toMatchObject({
        attention: { category },
        expression,
        expressionWeight,
        motion,
        placeholder,
        speaking: isStreaming,
      });
      expect(harness.reactions).toEqual([]);
    },
  );

  it("selects the actual normalized panel target and reports category changes", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.setSnapshot(makeSnapshot(2n, {
      mode: "needsApproval",
      panelTarget: { x: 0.82, y: 0.31 },
    }));

    expect(harness.persistent.at(-1)?.attention).toEqual({
      category: "panel",
      target: { x: 0.82, y: 0.31 },
    });
    expect(harness.attentionCategories).toEqual(["neutral", "panel"]);
  });

  it("uses the exact panel target for input when known and user gaze otherwise", () => {
    const withPanel = createHarness();
    withPanel.director.setSnapshot(makeSnapshot(1n, {
      mode: "needsInput",
      panelTarget: { x: 0.18, y: 0.72 },
    }));
    expect(withPanel.persistent.at(-1)?.attention).toEqual({
      category: "panel",
      target: { x: 0.18, y: 0.72 },
    });

    const withoutPanel = createHarness();
    withoutPanel.director.setSnapshot(makeSnapshot(1n, {
      mode: "needsInput",
      panelTarget: null,
    }));
    expect(withoutPanel.persistent.at(-1)?.attention).toEqual({
      category: "user",
      target: { x: 0.5, y: 0.35 },
    });
  });

  it("silently hydrates once and rejects duplicate or stale snapshots", () => {
    const harness = createHarness();

    expect(harness.director.setSnapshot(makeSnapshot(10n))).toBe(true);
    expect(harness.director.setSnapshot(makeSnapshot(10n, { mode: "working" }))).toBe(false);
    expect(harness.director.setSnapshot(makeSnapshot(9n, { mode: "error" }))).toBe(false);

    expect(harness.persistent).toHaveLength(1);
    expect(harness.reactions).toEqual([]);
  });

  it("reapplies only the current snapshot when explicitly replayed", () => {
    const harness = createHarness();
    const snapshot = makeSnapshot(10n);
    harness.director.setSnapshot(snapshot);

    expect(harness.director.replaySnapshot(snapshot)).toBe(true);
    expect(harness.director.replaySnapshot(makeSnapshot(9n))).toBe(false);
    expect(harness.persistent).toHaveLength(2);
  });

  it("cancels active work but preserves pending semantics on same-epoch replay", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(9n, { mode: "needsInput" }));
    harness.director.dispatchEvent(makeEvent(1n, "normal", "requestArrived"));
    harness.advance(160);
    harness.lifecycle(0, "started");
    const snapshot = makeSnapshot(10n, { mode: "error" });
    harness.director.setSnapshot(snapshot);
    harness.director.dispatchEvent(makeEvent(2n, "critical", "turnFailed"));

    expect(harness.director.replaySnapshot(snapshot)).toBe(true);

    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.director.hasActiveReaction).toBe(true);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual(["hand_raising"]);
    harness.lifecycle(0, "finished");
    expect(harness.completed).toEqual([]);
    harness.advance(160);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "hand_raising",
      "thoughtful_head_shake",
    ]);
    harness.lifecycle(1, "started");
    harness.lifecycle(1, "finished");
    harness.advance(800);
    expect(harness.completed).toEqual([2n]);
  });

  it("keeps one active reaction and the highest-priority latest pending reaction", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));

    expect(harness.director.dispatchEvent(makeCompletion(1n, "standard"))).toBe(true);
    harness.advance(160);
    harness.lifecycle(0, "started");
    harness.director.setSnapshot(makeSnapshot(2n, { mode: "needsInput" }));
    expect(harness.director.dispatchEvent(makeEvent(2n, "ambient", "requestArrived"))).toBe(true);
    harness.director.setSnapshot(makeSnapshot(3n, { mode: "error" }));
    expect(harness.director.dispatchEvent(makeEvent(3n, "critical", "turnFailed"))).toBe(true);
    harness.director.setSnapshot(makeSnapshot(4n));
    expect(harness.director.dispatchEvent(makeEvent(4n, "attention", "turnInterrupted"))).toBe(true);

    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual(["acknowledging"]);
    harness.lifecycle(0, "finished");
    harness.advance(1_200);
    harness.advance(160);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "acknowledging",
    ]);
    harness.advance(800);
    expect(harness.completed).toEqual([1n, 4n]);
  });

  it("reports active reaction state for adaptive frame scheduling", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n, { mode: "needsInput" }));

    expect(harness.director.hasActiveReaction).toBe(false);
    harness.director.dispatchEvent(makeEvent(1n, "normal", "requestArrived"));
    expect(harness.director.hasActiveReaction).toBe(true);
    harness.advance(160);
    harness.lifecycle(0, "started");
    harness.lifecycle(0, "finished");
    harness.advance(800);
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it("keeps the reserved dancing field playback-inert", () => {
    const harness = createHarness();

    harness.director.setSnapshot(makeSnapshot(1n, { dancing: true }));
    harness.director.setSnapshot(makeSnapshot(2n, { dancing: false }));

    expect(harness.director.hasActiveReaction).toBe(false);
    expect(harness.reactions).toEqual([]);
    expect(harness.cancelReaction).not.toHaveBeenCalled();
  });

  it("preserves active and pending reactions across renderer-only snapshot changes", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n, { mode: "needsInput" }));
    harness.director.dispatchEvent(makeEvent(1n, "normal", "requestArrived"));
    harness.advance(160);
    harness.lifecycle(0, "started");

    expect(
      harness.director.setSnapshot(makeSnapshot(2n, {
        mode: "needsInput",
        panelTarget: { x: 0.8, y: 0.35 },
        renderPolicy: "idle",
        scale: "large",
      })),
    ).toBe(true);

    expect(harness.cancelReaction).not.toHaveBeenCalled();
    expect(harness.director.hasActiveReaction).toBe(true);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual(["hand_raising"]);
  });

  it("does not ask the motion port to return to idle for an orthogonal snapshot", () => {
    const port: BehaviorMotionPort = {
      cancelReaction: vi.fn(),
      playReaction: vi.fn(),
      requestMotion: vi.fn(),
    };
    const director = new BehaviorDirector(new VrmBehaviorApplicator(port));
    director.setSnapshot(makeSnapshot(1n));
    director.dispatchEvent(makeCompletion(1n, "standard"));
    vi.mocked(port.requestMotion).mockClear();

    director.setSnapshot(makeSnapshot(2n, {
      panelTarget: { x: 0.8, y: 0.35 },
      renderPolicy: "idle",
      scale: "large",
    }));

    expect(port.cancelReaction).not.toHaveBeenCalled();
    expect(port.requestMotion).not.toHaveBeenCalled();
  });

  it("does not cancel a committed semantic act for a same-epoch mode change", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n, { mode: "needsInput" }));
    harness.director.dispatchEvent(makeEvent(1n, "normal", "requestArrived"));
    harness.advance(160);
    harness.lifecycle(0, "started");

    harness.director.setSnapshot(makeSnapshot(2n, { mode: "working" }));

    expect(harness.cancelReaction).not.toHaveBeenCalled();
    expect(harness.director.hasActiveReaction).toBe(true);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual(["hand_raising"]);
  });

  it("rejects duplicate and stale event sequences", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n, { mode: "needsInput" }));

    expect(harness.director.dispatchEvent(makeEvent(4n, "normal", "requestArrived"))).toBe(true);
    expect(harness.director.dispatchEvent(makeEvent(4n, "critical", "turnFailed"))).toBe(false);
    expect(harness.director.dispatchEvent(makeEvent(3n, "critical", "turnFailed"))).toBe(false);
    expect(harness.director.hasActiveReaction).toBe(true);
  });

  it("clears epoch-bound reactions and dedupe state when the context epoch changes", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(10n, { mode: "needsInput" }));
    harness.director.dispatchEvent(makeEvent(9n, "normal", "requestArrived"));

    expect(harness.director.setSnapshot(makeSnapshot(0n, {
      contextEpoch: 1n,
    }))).toBe(true);
    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.director.hasActiveReaction).toBe(false);
    expect(harness.completed).toEqual([]);
    expect(harness.director.dispatchEvent(
      makeEvent(11n, "normal", "requestArrived"),
    )).toBe(false);
    expect(harness.director.dispatchEvent(
      makeEvent(1n, "attention", "exceptionalSuccess", 1n),
    )).toBe(true);
    harness.advance(160);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "fist_pump",
    ]);
  });

  it("rejects stale critical snapshots without invalidating the current act", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(5n, {
      contextEpoch: 2n,
      mode: "needsInput",
    }));
    harness.director.dispatchEvent(
      makeEvent(1n, "attention", "requestArrived", 2n),
    );
    harness.advance(160);
    harness.lifecycle(0, "started");

    expect(harness.director.setSnapshot(makeSnapshot(99n, {
      avatar: "male",
      contextEpoch: 1n,
    }))).toBe(false);
    expect(harness.director.setSnapshot(makeSnapshot(4n, {
      avatar: "male",
      contextEpoch: 2n,
    }))).toBe(false);
    expect(harness.cancelReaction).not.toHaveBeenCalled();
    expect(harness.director.hasActiveReaction).toBe(true);
  });

  it.each([
    { reducedMotion: true },
    { renderPolicy: "suspended" as const },
    { contextEpoch: 1n, revision: 0n },
  ])("invalidates active semantics for critical snapshot changes", (overrides) => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n, { mode: "needsInput" }));
    harness.director.dispatchEvent(makeEvent(1n, "attention", "requestArrived"));
    harness.advance(160);
    harness.lifecycle(0, "started");

    harness.director.setSnapshot(makeSnapshot(
      overrides.revision ?? 2n,
      { mode: "needsInput", ...overrides },
    ));
    harness.lifecycle(0, "cancelled");
    harness.lifecycle(0, "finished");
    harness.advance(2_000);

    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.completed).toEqual([]);
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it("maps both completion variants to acknowledging and exceptional success to Fist Pump", () => {
    const cases: Array<[CharacterEvent, BehaviorReaction["motion"]]> = [
      [makeCompletion(1n, "standard"), "acknowledging"],
      [makeCompletion(1n, "external"), "acknowledging"],
      [makeEvent(1n, "attention", "exceptionalSuccess"), "fist_pump"],
    ];

    for (const [event, expected] of cases) {
      const harness = createHarness();
      harness.director.setSnapshot(makeSnapshot(1n));
      harness.director.dispatchEvent(event);
      harness.advance(160);
      expect(harness.reactions[0]?.reaction.motion).toBe(expected);
    }
  });

  it("suppresses full-body reactions under reduced motion", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n, {
      mode: "error",
      reducedMotion: true,
    }));

    harness.director.dispatchEvent(makeEvent(1n, "critical", "turnFailed"));
    harness.advance(160);
    harness.advance(800);
    expect(harness.reactions).toEqual([]);
    expect(harness.completed).toEqual([1n]);
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it("ignores obsolete completion callbacks after disposal advances generation", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n, { mode: "needsInput" }));
    harness.director.dispatchEvent(makeEvent(1n, "normal", "requestArrived"));
    harness.director.dispose();

    harness.advance(160);
    harness.lifecycle(0, "started");
    harness.lifecycle(0, "finished");

    expect(harness.completed).toEqual([]);
    expect(harness.cancelReaction).toHaveBeenCalledOnce();
  });

  it("owns pointer target selection without interpolating it", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.setPointer({ x: 1, y: 0, directInteraction: true });
    harness.director.tick(0.125, {
      blinkWeight: 0.5,
      vowelWeight: 0.2,
    });

    expect(harness.procedural.at(-1)).toEqual({
      attention: {
        category: "pointer",
        target: { x: 1, y: 0 },
      },
      blinkWeight: 0.5,
      expression: null,
      expressionWeight: 0,
      vowelWeight: 0.2,
    });

    harness.director.setPointer(null);
    harness.director.tick(0.125, { blinkWeight: 0.25, vowelWeight: 0.2 });
    expect(harness.procedural.at(-1)?.attention).toEqual({
      category: "neutral",
      target: { x: 0.5, y: 0.5 },
    });

    harness.director.setPointer({ x: 1, y: 0, directInteraction: true });
    harness.director.setSnapshot(makeSnapshot(2n, {
      mode: "working",
      reducedMotion: true,
    }));
    harness.director.tick(0.125, {
      blinkWeight: 0.25,
      vowelWeight: 0.2,
    });
    expect(harness.procedural.at(-1)).toEqual({
      attention: {
        category: "work",
        target: { x: 0.5, y: 0.45 },
      },
      blinkWeight: 0.25,
      expression: null,
      expressionWeight: 0,
      vowelWeight: 0.2,
    });
  });
});

function createHarness() {
  const persistent: PersistentBehavior[] = [];
  const procedural: ProceduralBehavior[] = [];
  const reactions: Array<{
    reaction: BehaviorReaction;
    generation: number;
    lifecycle: (phase: ReactionLifecyclePhase) => void;
  }> = [];
  const completed: bigint[] = [];
  const attentionCategories: string[] = [];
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
    (category) => attentionCategories.push(category),
    clock,
  );
  return {
    attentionCategories,
    cancelReaction,
    completed,
    advance: (milliseconds: number) => {
      clock.now += milliseconds;
      director.tick(milliseconds / 1_000, { blinkWeight: 0, vowelWeight: 0 });
    },
    lifecycle: (index: number, phase: ReactionLifecyclePhase) => {
      reactions[index]?.lifecycle(phase);
    },
    director,
    persistent,
    procedural,
    reactions,
  };
}

function makeSnapshot(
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

function makeEvent(
  sequence: bigint,
  importance: CharacterEvent["importance"],
  kind: "turnInterrupted" | "turnFailed" | "requestArrived" | "exceptionalSuccess",
  contextEpoch = 0n,
): CharacterEvent {
  return {
    protocolVersion: 3,
    sequence,
    contextEpoch,
    occurredAtMilliseconds: 1_000n,
    importance,
    kind,
  };
}

function makeCompletion(
  sequence: bigint,
  completion: "external" | "standard",
): CharacterEvent {
  return {
    protocolVersion: 3,
    sequence,
    contextEpoch: 0n,
    occurredAtMilliseconds: 1_000n,
    importance: "normal",
    kind: "turnCompleted",
    completion,
  };
}
