import { describe, expect, it, vi } from "vitest";

import {
  BehaviorDirector,
  pointerEasingFactor,
  type BehaviorReaction,
  type BehaviorSink,
  type PersistentBehavior,
  type ProceduralBehavior,
} from "./behaviorDirector";
import type { CharacterEvent, CharacterSnapshot } from "./protocol";
import {
  VrmBehaviorApplicator,
  type BehaviorMotionPort,
} from "./vrmBehaviorApplicator";

describe("BehaviorDirector", () => {
  it.each([
    ["offline", false, "subdued", "ambient", "breathing_idle", false, 1],
    ["connecting", false, "searching", "searching", "breathing_idle", false, 1],
    ["needsFolder", false, "neutral", "panel", "breathing_idle", false, 1],
    ["ready", false, "neutral", "ambient", "breathing_idle", false, 1],
    ["unknown", false, "neutral", "ambient", "breathing_idle", false, 1],
    ["working", false, "focused", "focused", "breathing_idle", true, 1],
    ["working", true, "focused", "focused", "breathing_idle", false, 1],
    ["needsApproval", false, "surprised", "panel", "breathing_idle", false, 1],
    ["needsAttention", false, "surprised", "panel", "breathing_idle", false, 1],
    ["needsInput", false, "surprised", "user", "breathing_idle", false, 1],
    ["error", false, "sad", "ambient", "breathing_idle", false, 0.35],
  ] as const)(
    "maps %s streaming=%s to persistent behavior",
    (mode, isStreaming, expression, gaze, motion, placeholder, expressionWeight) => {
      const harness = createHarness();

      expect(harness.director.setSnapshot(makeSnapshot(1n, { mode, isStreaming }))).toBe(true);

      expect(harness.persistent.at(-1)).toMatchObject({
        expression,
        expressionWeight,
        gaze,
        motion,
        placeholder,
        speaking: isStreaming,
      });
      expect(harness.reactions).toEqual([]);
    },
  );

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
    const snapshot = makeSnapshot(10n);
    harness.director.setSnapshot(snapshot);
    harness.director.dispatchEvent(makeEvent(1n, "normal", "requestArrived"));
    harness.director.dispatchEvent(makeEvent(2n, "critical", "turnFailed"));

    expect(harness.director.replaySnapshot(snapshot)).toBe(true);

    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.director.hasActiveReaction).toBe(true);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "acknowledging",
      "thoughtful_head_shake",
    ]);
    harness.complete(0);
    expect(harness.completed).toEqual([]);
    harness.complete(1);
    expect(harness.completed).toEqual([2n]);
  });

  it("keeps one active reaction and the highest-priority latest pending reaction", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));

    expect(harness.director.dispatchEvent(makeEvent(1n, "normal", "requestArrived"))).toBe(true);
    expect(harness.director.dispatchEvent(makeEvent(2n, "ambient", "requestArrived"))).toBe(true);
    expect(harness.director.dispatchEvent(makeEvent(3n, "critical", "turnFailed"))).toBe(true);
    expect(harness.director.dispatchEvent(makeEvent(4n, "attention", "turnInterrupted"))).toBe(true);

    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual(["acknowledging"]);
    harness.complete(0);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "acknowledging",
      "thoughtful_head_shake",
    ]);
    harness.complete(1);
    expect(harness.completed).toEqual([1n, 3n]);
  });

  it("reports active reaction state for adaptive frame scheduling", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));

    expect(harness.director.hasActiveReaction).toBe(false);
    harness.director.dispatchEvent(makeEvent(1n, "normal", "requestArrived"));
    expect(harness.director.hasActiveReaction).toBe(true);
    harness.complete(0);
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
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.dispatchEvent(makeEvent(1n, "normal", "requestArrived"));
    harness.director.dispatchEvent(makeEvent(2n, "critical", "turnFailed"));

    expect(
      harness.director.setSnapshot(makeSnapshot(2n, {
        panelTarget: { x: 0.8, y: 0.35 },
        renderPolicy: "idle",
        scale: "large",
      })),
    ).toBe(true);

    expect(harness.cancelReaction).not.toHaveBeenCalled();
    expect(harness.director.hasActiveReaction).toBe(true);
    harness.complete(0);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "acknowledging",
      "thoughtful_head_shake",
    ]);
  });

  it("does not ask the motion port to return to idle for an orthogonal snapshot", () => {
    const port: BehaviorMotionPort = {
      cancelReaction: vi.fn(),
      playReaction: vi.fn(),
      requestMotion: vi.fn(),
    };
    const director = new BehaviorDirector(new VrmBehaviorApplicator(port));
    director.setSnapshot(makeSnapshot(1n));
    director.dispatchEvent(makeEvent(1n, "normal", "requestArrived"));
    vi.mocked(port.requestMotion).mockClear();

    director.setSnapshot(makeSnapshot(2n, {
      panelTarget: { x: 0.8, y: 0.35 },
      renderPolicy: "idle",
      scale: "large",
    }));

    expect(port.cancelReaction).not.toHaveBeenCalled();
    expect(port.requestMotion).not.toHaveBeenCalled();
  });

  it("cancels the active reaction but preserves the pending event on a same-epoch change", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.dispatchEvent(makeEvent(1n, "normal", "requestArrived"));
    harness.director.dispatchEvent(makeEvent(2n, "critical", "turnFailed"));

    harness.director.setSnapshot(makeSnapshot(2n, { mode: "needsInput" }));

    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.director.hasActiveReaction).toBe(true);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "acknowledging",
      "thoughtful_head_shake",
    ]);
    harness.complete(0);
    expect(harness.completed).toEqual([]);
    harness.complete(1);
    expect(harness.completed).toEqual([2n]);
  });

  it("rejects duplicate and stale event sequences", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));

    expect(harness.director.dispatchEvent(makeEvent(4n, "normal", "requestArrived"))).toBe(true);
    expect(harness.director.dispatchEvent(makeEvent(4n, "critical", "turnFailed"))).toBe(false);
    expect(harness.director.dispatchEvent(makeEvent(3n, "critical", "turnFailed"))).toBe(false);
    expect(harness.reactions).toHaveLength(1);
  });

  it("clears epoch-bound reactions and dedupe state when the context epoch changes", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(10n));
    harness.director.dispatchEvent(makeEvent(9n, "normal", "requestArrived"));
    harness.director.dispatchEvent(makeEvent(10n, "critical", "turnFailed"));

    expect(harness.director.setSnapshot(makeSnapshot(0n, {
      contextEpoch: 1n,
    }))).toBe(true);
    expect(harness.cancelReaction).toHaveBeenCalledOnce();
    expect(harness.director.hasActiveReaction).toBe(false);
    harness.complete(0);
    expect(harness.completed).toEqual([]);
    expect(harness.director.dispatchEvent(
      makeEvent(11n, "normal", "requestArrived"),
    )).toBe(false);
    expect(harness.director.dispatchEvent(
      makeEvent(1n, "attention", "exceptionalSuccess", 1n),
    )).toBe(true);
    expect(harness.reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "acknowledging",
      "acknowledging",
    ]);
  });

  it("maps both completion variants and exceptional success to nods", () => {
    const cases: Array<[CharacterEvent, BehaviorReaction["motion"]]> = [
      [makeCompletion(1n, "standard"), "acknowledging"],
      [makeCompletion(1n, "external"), "acknowledging"],
      [makeEvent(1n, "attention", "exceptionalSuccess"), "acknowledging"],
    ];

    for (const [event, expected] of cases) {
      const harness = createHarness();
      harness.director.setSnapshot(makeSnapshot(1n));
      harness.director.dispatchEvent(event);
      expect(harness.reactions[0]?.reaction.motion).toBe(expected);
    }
  });

  it("suppresses full-body reactions under reduced motion", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n, { reducedMotion: true }));

    harness.director.dispatchEvent(makeEvent(1n, "critical", "turnFailed"));
    harness.director.dispatchEvent(makeEvent(2n, "critical", "turnInterrupted"));

    expect(harness.reactions).toEqual([]);
    expect(harness.completed).toEqual([1n, 2n]);
    expect(harness.director.hasActiveReaction).toBe(false);
  });

  it("ignores obsolete completion callbacks after disposal advances generation", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.dispatchEvent(makeEvent(1n, "normal", "requestArrived"));
    harness.director.dispose();

    harness.complete(0);

    expect(harness.completed).toEqual([]);
    expect(harness.cancelReaction).toHaveBeenCalledOnce();
  });

  it("eases pointer following by 1-exp(-8*delta) and disables it for reduced motion", () => {
    const harness = createHarness();
    harness.director.setSnapshot(makeSnapshot(1n));
    harness.director.setPointer({ x: 1, y: 0, directInteraction: true });
    harness.director.tick(0.125, {
      blinkWeight: 0.5,
      unattendedGaze: null,
      vowelWeight: 0.2,
    });

    const factor = 1 - Math.exp(-1);
    expect(pointerEasingFactor(0.125)).toBeCloseTo(factor);
    expect(harness.procedural.at(-1)).toEqual({
      blinkWeight: 0.5,
      pointer: {
        x: 0.5 + 0.5 * factor,
        y: 0.5 - 0.5 * factor,
      },
      unattendedGaze: null,
      vowelWeight: 0.2,
    });

    harness.director.setSnapshot(makeSnapshot(2n, { reducedMotion: true }));
    harness.director.tick(0.125, {
      blinkWeight: 0.25,
      unattendedGaze: { x: 1, y: 1 },
      vowelWeight: 0.2,
    });
    expect(harness.procedural.at(-1)).toMatchObject({
      blinkWeight: 0.25,
      pointer: null,
      unattendedGaze: null,
    });
  });
});

function createHarness() {
  const persistent: PersistentBehavior[] = [];
  const procedural: ProceduralBehavior[] = [];
  const reactions: Array<{
    reaction: BehaviorReaction;
    generation: number;
    completion: () => void;
  }> = [];
  const completed: bigint[] = [];
  const cancelReaction = vi.fn();
  const sink: BehaviorSink = {
    applyPersistent: (behavior) => persistent.push(behavior),
    applyProcedural: (behavior) => procedural.push(behavior),
    cancelReaction,
    playReaction: (reaction, generation, completion) => {
      reactions.push({ reaction, generation, completion });
    },
  };
  const director = new BehaviorDirector(sink, (sequence) => completed.push(sequence));
  return {
    cancelReaction,
    completed,
    complete: (index: number) => reactions[index]?.completion(),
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
