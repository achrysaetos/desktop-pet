import { describe, expect, it, vi } from "vitest";

import { AttentionController } from "./attentionController";
import {
  BEHAVIOR_DEFINITIONS,
  type BehaviorDefinition,
  type BehaviorId,
} from "./behaviorDefinitions";
import {
  BehaviorDirector,
  type BehaviorClock,
  type BehaviorPresentation,
  type BehaviorSink,
} from "./behaviorDirector";
import { DecisionTrace } from "./decisionTrace";
import { motionDefinition, type MotionId } from "./motionManifest";
import type { CharacterEvent, CharacterSnapshot } from "./protocol";
import { SeededBehaviorRandom, type BehaviorRandom } from "./seededRandom";

const temperament = {
  vitality: 0.41,
  curiosity: 0.47,
  sociability: 0.53,
  expressiveness: 0.59,
  seed: 7n,
} as const;

describe("BehaviorDirector", () => {
  it("runs request attention through notice, perform, and settle exactly once", () => {
    const harness = createHarness({
      definitions: only("quietPresence", "requestAttention", "acknowledge"),
    });
    harness.director.setSnapshot(snapshot(1n));
    const before = harness.director.lifeState;

    expect(harness.director.dispatchEvent(event(1n, "normal", "requestArrived"))).toBe(true);

    expect(harness.presentations.at(-1)).toMatchObject({
      expression: "surprised",
      attention: { target: "panel" },
    });
    expect(harness.plays).toEqual([]);

    harness.advance(119);
    expect(harness.plays).toEqual([]);
    harness.advance(231);
    expect(harness.plays).toHaveLength(1);
    expect(motionDefinition(harness.plays[0]!.request.motion).loop).toBe("once");

    harness.finish(0, "finished");
    const after = harness.director.lifeState;
    expect(after.engagement).toBeGreaterThan(before.engagement);
    expect(harness.presentations.at(-1)).toMatchObject({
      expression: "focused",
      attention: { target: "panel" },
    });
    expect(harness.completed).toEqual([1n]);

    harness.finish(0, "finished");
    expect(harness.director.lifeState).toEqual(after);
    expect(harness.completed).toEqual([1n]);

    harness.advance(3_000);
    expect(harness.director.hasActiveReaction).toBe(false);
    expect(harness.presentations.at(-1)).toMatchObject({
      expression: "neutral",
      attention: { target: "ambient" },
    });
  });

  it("applies each accepted outcome impulse once before behavior completion", () => {
    const success = createHarness({
      definitions: only("quietPresence", "acknowledge"),
    });
    success.director.setSnapshot(snapshot(1n));

    expect(success.director.dispatchEvent(completionEvent(1n, "normal", "standard"))).toBe(true);
    const positiveAfterglow = success.director.lifeState.valence;
    expect(positiveAfterglow).toBeGreaterThan(0);
    expect(success.director.dispatchEvent(completionEvent(1n, "normal", "standard"))).toBe(false);
    expect(success.director.lifeState.valence).toBe(positiveAfterglow);

    const failure = createHarness({
      definitions: only("quietPresence", "recover"),
    });
    failure.director.setSnapshot(snapshot(1n));
    failure.director.dispatchEvent(event(1n, "normal", "turnFailed"));
    expect(failure.director.lifeState.valence).toBeLessThan(0);

    const interruption = createHarness({
      definitions: only("quietPresence", "recover"),
    });
    interruption.director.setSnapshot(snapshot(1n));
    interruption.director.dispatchEvent(event(1n, "normal", "turnInterrupted"));
    expect(interruption.director.lifeState.valence).toBeLessThan(0);
  });

  it("lets recovery move failure valence toward neutral without becoming positive", () => {
    const harness = createHarness({
      definitions: only("quietPresence", "recover"),
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(event(1n, "normal", "turnFailed"));
    const failed = harness.director.lifeState.valence;

    harness.advance(350);
    harness.finish(0, "finished");

    expect(failed).toBeLessThan(0);
    expect(harness.director.lifeState.valence).toBeGreaterThan(failed);
    expect(harness.director.lifeState.valence).toBeLessThanOrEqual(0);
  });

  it("lets a critical failure interrupt a finish-perform act but queues an ordinary event", () => {
    const harness = createHarness({
      definitions: only("quietPresence", "celebrate", "acknowledge", "recover"),
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(explicitEvent(1n, "normal", "arms"));
    harness.advance(350);
    expect(harness.plays).toHaveLength(1);

    harness.director.dispatchEvent(completionEvent(2n, "normal", "standard"));
    expect(harness.cancelFullBody).not.toHaveBeenCalled();
    expect(harness.plays).toHaveLength(1);

    harness.director.dispatchEvent(event(3n, "critical", "turnFailed"));
    expect(harness.cancelFullBody).toHaveBeenCalledOnce();
    expect(harness.presentations.at(-1)?.expression).toBe("sad");
    harness.advance(120);
    expect(harness.plays).toHaveLength(2);
    expect(motionDefinition(harness.plays[1]!.request.motion).family).toBe("recover");

    harness.finish(0, "finished");
    expect(harness.completed).toEqual([]);
  });

  it("does not coalesce a critical failure into an active normal recovery", () => {
    const harness = createHarness({
      definitions: only("quietPresence", "recover"),
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(event(1n, "normal", "turnInterrupted"));
    harness.advance(350);

    harness.director.dispatchEvent(event(2n, "critical", "turnFailed"));

    expect(harness.cancelFullBody).toHaveBeenCalledOnce();
    harness.advance(120);
    expect(harness.plays).toHaveLength(2);
  });

  it("coalesces equivalent requests and keeps only the highest-priority pending event", () => {
    const harness = createHarness({
      definitions: [
        definition("quietPresence"),
        cloneDefinition("celebrate", {
          motionDebtCost: 0,
          motions: ["nod"],
        }),
        definition("acknowledge"),
        definition("recover"),
      ],
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(explicitEvent(1n, "normal", "snake"));
    harness.advance(350);

    harness.director.dispatchEvent(completionEvent(2n, "normal", "standard"));
    harness.director.dispatchEvent(event(3n, "attention", "turnInterrupted"));
    harness.director.dispatchEvent(completionEvent(4n, "normal", "external"));
    harness.finish(0, "finished");
    harness.advance(3_000);

    expect(harness.presentations.at(-1)?.expression).toBe("sad");
    harness.advance(350);
    expect(harness.plays).toHaveLength(2);
    expect(motionDefinition(harness.plays[1]!.request.motion).family).toBe("recover");

    const coalesced = createHarness({
      definitions: only("quietPresence", "requestAttention", "acknowledge"),
    });
    coalesced.director.setSnapshot(snapshot(1n));
    coalesced.director.dispatchEvent(event(1n, "normal", "requestArrived"));
    coalesced.director.dispatchEvent(event(2n, "attention", "requestArrived"));
    coalesced.advance(350);
    expect(coalesced.plays).toHaveLength(1);
  });

  it("drops an expired completion event instead of starting body motion late", () => {
    const harness = createHarness({
      definitions: only("quietPresence", "celebrate", "acknowledge"),
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(explicitEvent(1n, "normal", "arms"));
    harness.advance(350);
    harness.director.dispatchEvent(completionEvent(2n, "normal", "standard"));

    harness.advance(20_000);
    harness.finish(0, "finished");
    harness.advance(3_000);
    harness.advance(350);

    expect(harness.plays).toHaveLength(1);
  });

  it("keeps quiet eligible and selects it for working suppression and high motion debt", () => {
    const working = createHarness({
      definitions: only("quietPresence", "think", "speakGesture"),
    });
    working.director.setSnapshot(snapshot(1n));
    working.director.setSnapshot(snapshot(2n, {
      mode: "working",
      isStreaming: true,
    }));
    working.advance(350);
    expect(working.plays).toEqual([]);
    expect(working.presentations.at(-1)).toMatchObject({
      expression: "focused",
      speaking: true,
    });

    const costlyCelebrate = cloneDefinition("celebrate", {
      cooldownMilliseconds: 0,
      motionDebtCost: 1,
    });
    const indebted = createHarness({
      definitions: [
        definition("quietPresence"),
        costlyCelebrate,
        definition("requestAttention"),
        definition("acknowledge"),
      ],
    });
    indebted.director.setSnapshot(snapshot(1n));
    indebted.director.dispatchEvent(explicitEvent(1n, "normal", "arms"));
    indebted.advance(350);
    indebted.finish(0, "finished");
    expect(indebted.director.motionDebt).toBe(0.75);
    indebted.advance(3_000);
    indebted.director.dispatchEvent(event(2n, "normal", "requestArrived"));
    indebted.advance(350);
    expect(indebted.plays).toHaveLength(1);
  });

  it("opens a seeded rare opportunity for think and streaming talk gestures", () => {
    const thinking = createHarness({
      random: new RecordingRandom([0, 0, 0, 0]),
      definitions: only("quietPresence", "think", "speakGesture"),
    });
    thinking.director.setSnapshot(snapshot(1n, { mode: "working" }));
    thinking.advance(7_000);
    thinking.advance(300);

    expect(thinking.plays).toHaveLength(1);
    expect(thinking.director.readDebugState().activeBehavior).toBe("think");

    const speaking = createHarness({
      random: new RecordingRandom([0, 0, 0, 0]),
      definitions: only("quietPresence", "think", "speakGesture"),
    });
    speaking.director.setSnapshot(snapshot(1n, {
      mode: "working",
      isStreaming: true,
    }));
    speaking.advance(7_000);
    speaking.advance(300);

    expect(speaking.plays).toHaveLength(1);
    expect(speaking.director.readDebugState().activeBehavior).toBe("speakGesture");
  });

  it("keeps ordinary working ambient reconsiderations quiet", () => {
    const harness = createHarness({
      random: new RecordingRandom([0, 0, 0, 0.9]),
      definitions: only("quietPresence", "think", "speakGesture"),
    });
    harness.director.setSnapshot(snapshot(1n, {
      mode: "working",
      isStreaming: true,
    }));

    harness.advance(7_000);
    harness.advance(300);

    expect(harness.plays).toEqual([]);
    expect(harness.presentations.at(-1)).toMatchObject({
      expression: "focused",
      speaking: true,
    });
  });

  it("adds the exact performed-motion intensity contribution to motion debt once", () => {
    const harness = createHarness({
      definitions: [
        definition("quietPresence"),
        cloneDefinition("acknowledge", {
          cooldownMilliseconds: 0,
          motionDebtCost: 0.02,
          motions: ["nod"],
        }),
      ],
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(completionEvent(1n, "normal", "standard"));
    harness.advance(350);

    harness.finish(0, "finished");
    expect(harness.director.motionDebt).toBeCloseTo(0.145, 10);

    harness.finish(0, "finished");
    expect(harness.director.motionDebt).toBeCloseTo(0.145, 10);
  });

  it("does not apply autonomous working suppression to semantic request events", () => {
    const harness = createHarness({
      definitions: only("quietPresence", "requestAttention", "acknowledge"),
    });
    harness.director.setSnapshot(snapshot(1n, {
      mode: "working",
      isStreaming: true,
    }));

    harness.director.dispatchEvent(event(1n, "normal", "requestArrived"));
    harness.advance(350);

    expect(harness.plays).toHaveLength(1);
    expect(["attention", "acknowledge"]).toContain(
      motionDefinition(harness.plays[0]!.request.motion).family,
    );
  });

  it("restricts low-energy self-adjustments to yawn and relief motions", () => {
    const harness = createHarness({
      random: new RecordingRandom([0]),
      definitions: [
        definition("quietPresence"),
        cloneDefinition("celebrate", {
          cooldownMilliseconds: 0,
          effects: { energy: -1 },
          motionDebtCost: 0,
        }),
        definition("selfAdjust"),
      ],
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(explicitEvent(1n, "normal", "arms"));
    harness.advance(350);
    harness.finish(0, "finished");
    harness.advance(3_000);

    harness.advance(3_650);
    harness.advance(350);

    expect(harness.plays).toHaveLength(2);
    expect(["v2_yawn", "v2_relieved_sigh"]).toContain(
      harness.plays[1]!.request.motion,
    );
  });

  it("repeats seeded decisions and reseeds only when the temperament seed changes", () => {
    const first = seededSequence(98n);
    const second = seededSequence(98n);
    expect(first).toEqual(second);

    const random = new RecordingRandom([0.25, 0.75, 0.5]);
    const harness = createHarness({ random });
    harness.director.setSnapshot(snapshot(1n, {
      temperament: { ...temperament, seed: 31n },
    }));
    harness.director.setSnapshot(snapshot(2n, { mode: "unknown", temperament: {
      ...temperament,
      seed: 31n,
    } }));
    harness.director.setSnapshot(snapshot(3n, { temperament: {
      ...temperament,
      seed: 32n,
    } }));

    expect(random.reseeds).toEqual([31n, 32n]);
  });

  it("chooses only inside the top score band", () => {
    const trace = new DecisionTrace();
    const random = new RecordingRandom([0, 0.99, 0.99, 0.99]);
    const harness = createHarness({
      random,
      trace,
      definitions: only("quietPresence", "requestAttention", "acknowledge"),
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(event(1n, "normal", "requestArrived"));

    const selected = trace.entries().at(-1)!;
    const top = selected.eligible[0]!.score;
    const selectedScore = selected.eligible.find(({ id }) => id === selected.selected)!.score;
    expect(top - selectedScore).toBeLessThanOrEqual(0.15);
    expect(selected.eligible.filter(({ score }) => top - score <= 0.15).length).toBeLessThanOrEqual(3);
  });

  it("presents the same contextual idle recorded for a quiet decision", () => {
    const trace = new DecisionTrace();
    const harness = createHarness({
      trace,
      random: new RecordingRandom([0, 0.1, 0.9, 0.1, 0.9]),
      definitions: only("quietPresence", "think", "speakGesture"),
    });
    harness.director.setSnapshot(snapshot(1n));

    harness.director.setSnapshot(snapshot(2n, {
      mode: "working",
      isStreaming: true,
    }));

    expect(trace.entries().at(-1)!.selected).toBe("quietPresence");
    expect(harness.presentations.at(-1)!.motion).toBe(trace.entries().at(-1)!.motion);
  });

  it("scores interruption transition cost from the active full-body intensity", () => {
    const trace = new DecisionTrace();
    const harness = createHarness({
      trace,
      definitions: only("quietPresence", "celebrate", "play", "recover"),
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(explicitEvent(1n, "normal", "arms"));
    harness.advance(350);

    harness.director.dispatchEvent(event(2n, "critical", "turnFailed"));

    const recovery = trace.entries().at(-1)!;
    expect(recovery.selected).toBe("recover");
    expect(recovery.eligible[0]!.score).toBeCloseTo(5.1695, 4);
  });

  it("uses the dedicated 1.5 recovery cause strength for normal failures", () => {
    const trace = new DecisionTrace();
    const harness = createHarness({
      trace,
      definitions: only("quietPresence", "recover"),
    });
    harness.director.setSnapshot(snapshot(1n));

    harness.director.dispatchEvent(event(1n, "normal", "turnFailed"));

    const recovery = trace.entries().at(-1)!;
    expect(recovery.selected).toBe("recover");
    expect(recovery.eligible[0]!.score).toBeCloseTo(3.032, 4);
  });

  it("enforces cooldowns while allowing the only compatible critical fallback", () => {
    const recover = cloneDefinition("recover", { motions: ["head_shake"] });
    const harness = createHarness({
      definitions: [definition("quietPresence"), definition("acknowledge"), recover],
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(completionEvent(1n, "normal", "standard"));
    harness.advance(350);
    harness.finish(0, "finished");
    harness.advance(3_000);
    harness.director.dispatchEvent(completionEvent(2n, "normal", "standard"));
    harness.advance(350);
    expect(harness.plays).toHaveLength(1);

    harness.director.dispatchEvent(event(3n, "critical", "turnFailed"));
    harness.advance(120);
    harness.finish(1, "finished");
    harness.advance(3_000);
    harness.director.dispatchEvent(event(4n, "critical", "turnFailed"));
    harness.advance(120);

    expect(harness.plays.map(({ request }) => request.motion)).toEqual([
      expect.any(String),
      "head_shake",
      "head_shake",
    ]);
  });

  it("cancels an incompatible performance when reduced motion turns on and settles safely", () => {
    const harness = createHarness({
      definitions: only("quietPresence", "celebrate"),
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(explicitEvent(1n, "normal", "arms"));
    harness.advance(350);
    expect(motionDefinition(harness.plays[0]!.request.motion).reducedMotionSafe).toBe(false);

    harness.director.setSnapshot(snapshot(2n, { reducedMotion: true }));

    expect(harness.cancelFullBody).toHaveBeenCalledOnce();
    expect(motionDefinition(harness.presentations.at(-1)!.motion).reducedMotionSafe).toBe(true);
    expect(harness.presentations.at(-1)!.expression).toBe("happy");
    expect(harness.director.hasActiveReaction).toBe(true);
    harness.finish(0, "finished");
    expect(harness.completed).toEqual([1n]);
  });

  it("preserves an in-flight act across renderer-only snapshot changes", () => {
    const harness = createHarness({
      definitions: only("quietPresence", "requestAttention", "acknowledge"),
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(event(1n, "normal", "requestArrived"));
    harness.advance(350);
    const performing = harness.presentations.at(-1);

    harness.director.setSnapshot(snapshot(2n, {
      panelSide: "left",
      renderPolicy: "idle",
      scale: "large",
    }));

    expect(harness.cancelFullBody).not.toHaveBeenCalled();
    expect(harness.presentations.at(-1)).toEqual(performing);
    expect(harness.director.hasActiveReaction).toBe(true);
  });

  it("excludes the unavailable motion from every retry candidate profile", () => {
    const trace = new DecisionTrace();
    const harness = createHarness({
      trace,
      random: new RecordingRandom([0]),
      definitions: [
        definition("quietPresence"),
        cloneDefinition("celebrate", {
          cooldownMilliseconds: 0,
          minimumEnergy: 0,
          motionDebtCost: 0,
          motions: ["head_shake", "arms_dance"],
          stateAffinity: {},
          traitAffinity: {},
        }),
        cloneDefinition("play", {
          cooldownMilliseconds: 0,
          minimumEnergy: 0,
          motionDebtCost: 0,
          motions: ["v2_bashful"],
          stateAffinity: {},
          traitAffinity: {},
        }),
      ],
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(explicitEvent(1n, "normal", "snake"));
    harness.advance(350);
    expect(harness.plays[0]!.request.motion).toBe("head_shake");

    harness.finish(0, "unavailable");

    expect(harness.plays[1]!.request.motion).toBe("v2_bashful");
    const retry = trace.entries().filter(({ outcome }) => outcome === "selected").at(-1)!;
    expect(retry.eligible[0]!.id).toBe("play");
    expect(retry.eligible[0]!.score).toBeCloseTo(3.4125, 4);
    expect(retry.selected).toBe("play");
  });

  it("scores an interruption from the actual retry motion profile", () => {
    const trace = new DecisionTrace();
    const harness = createHarness({
      trace,
      random: new RecordingRandom([0]),
      definitions: [
        definition("quietPresence"),
        cloneDefinition("celebrate", {
          motions: ["arms_dance", "nod"],
        }),
        cloneDefinition("recover", { motions: ["head_shake"] }),
      ],
    });
    harness.director.setSnapshot(snapshot(1n));
    harness.director.dispatchEvent(explicitEvent(1n, "normal", "arms"));
    harness.advance(350);
    expect(harness.plays[0]!.request.motion).toBe("arms_dance");

    harness.finish(0, "unavailable");
    expect(harness.plays[1]!.request.motion).toBe("nod");

    harness.director.dispatchEvent(event(2n, "critical", "turnFailed"));

    const recovery = trace.entries().at(-1)!;
    expect(recovery.selected).toBe("recover");
    expect(recovery.eligible[0]!.score).toBeCloseTo(5.557, 4);
  });

  it("traces an unavailable motion, re-scores once, and settles without recursion", () => {
    const trace = new DecisionTrace();
    const harness = createHarness({
      trace,
      definitions: only("quietPresence", "acknowledge"),
    });
    harness.director.setSnapshot(snapshot(1n));
    const stateBefore = harness.director.lifeState;
    harness.director.dispatchEvent(completionEvent(1n, "normal", "standard"));
    harness.advance(350);

    const firstMotion = harness.plays[0]!.request.motion;
    harness.finish(0, "unavailable");
    expect(harness.plays).toHaveLength(2);
    expect(harness.plays[1]!.request.motion).not.toBe(firstMotion);
    harness.finish(1, "unavailable");

    expect(harness.plays).toHaveLength(2);
    expect(trace.entries().filter(({ outcome }) => outcome === "unavailable")).toHaveLength(2);
    expect(harness.completed).toEqual([1n]);
    expect({ ...harness.director.lifeState, valence: stateBefore.valence }).toEqual(stateBefore);
    expect(harness.director.lifeState.valence).toBeGreaterThan(0);
    expect(harness.director.motionDebt).toBe(0);
  });

  it("plays persistent dancing as rotating one-shots separated by settle", () => {
    const harness = createHarness({
      definitions: only("quietPresence", "celebrate", "play"),
      random: new RecordingRandom([0.1, 0.9, 0.2, 0.8, 0.3, 0.7]),
    });
    harness.director.setSnapshot(snapshot(1n, { dancing: true }));
    harness.advance(350);
    const first = harness.plays[0]!.request.motion;
    expect(motionDefinition(first)).toMatchObject({ role: "dance", loop: "once" });

    for (let index = 0; index < 7; index += 1) {
      harness.finish(index, "finished");
      harness.advance(3_000);
      harness.advance(350);
    }
    const motions = harness.plays.map(({ request }) => request.motion);

    expect(new Set(motions.slice(0, 7)).size).toBe(7);
    expect(motions.every((motion) =>
      motionDefinition(motion).role === "dance" &&
      motionDefinition(motion).loop === "once")).toBe(true);
    expect(motions.every((motion, index) => index === 0 || motion !== motions[index - 1])).toBe(true);
    expect(harness.completed).toEqual([]);
  });

  it("suppresses persistent dancing under reduced motion and resumes it afterward", () => {
    const harness = createHarness({
      definitions: only("quietPresence", "celebrate", "play"),
    });
    harness.director.setSnapshot(snapshot(1n, {
      dancing: true,
      reducedMotion: true,
    }));
    harness.advance(3_000);

    expect(harness.plays).toEqual([]);
    expect(harness.director.hasActiveReaction).toBe(false);

    harness.director.setSnapshot(snapshot(2n, {
      dancing: true,
      reducedMotion: false,
    }));
    harness.advance(350);
    expect(harness.plays).toHaveLength(1);
    expect(motionDefinition(harness.plays[0]!.request.motion).role).toBe("dance");
  });

  it("restarts persistent dancing generation-safely after replay and avatar replacement", () => {
    const harness = createHarness({
      definitions: only("quietPresence", "celebrate", "play"),
    });
    const first = snapshot(1n, { dancing: true });
    harness.director.setSnapshot(first);
    harness.advance(350);

    expect(harness.director.replaySnapshot(first)).toBe(true);
    expect(harness.cancelFullBody).toHaveBeenCalledOnce();
    harness.advance(350);
    expect(harness.plays).toHaveLength(2);
    harness.finish(0, "finished");
    expect(harness.director.hasActiveReaction).toBe(true);

    harness.director.setSnapshot(snapshot(2n, {
      avatar: "male",
      dancing: true,
    }));
    expect(harness.cancelFullBody).toHaveBeenCalledTimes(2);
    harness.advance(350);
    expect(harness.plays).toHaveLength(3);
  });

  it("preserves monotonic snapshot, event, replay, avatar, disposal, and physiology semantics", () => {
    const harness = createHarness();
    const first = snapshot(10n);
    expect(harness.director.setSnapshot(first)).toBe(true);
    expect(harness.director.setSnapshot(snapshot(10n, { mode: "error" }))).toBe(false);
    expect(harness.director.replaySnapshot(first)).toBe(true);
    expect(harness.director.dispatchEvent(event(2n, "normal", "requestArrived"))).toBe(true);
    expect(harness.director.dispatchEvent(event(1n, "critical", "turnFailed"))).toBe(false);
    harness.advance(350);

    harness.director.setSnapshot(snapshot(11n, { avatar: "male" }));
    expect(harness.cancelFullBody).toHaveBeenCalledOnce();
    harness.finish(0, "finished");
    expect(harness.completed).toEqual([]);

    harness.director.setPointer({ x: 0.5, y: 0.25 });
    harness.advance(16);
    expect(harness.physiology.at(-1)).toMatchObject({
      frame: { blinkWeight: 0.2, vowelWeight: 0.3 },
    });
    harness.director.dispose();
    expect(harness.director.dispatchEvent(event(3n, "critical", "turnFailed"))).toBe(false);
  });
});

class FakeClock implements BehaviorClock {
  public now = 0;
  public nowMilliseconds(): number {
    return this.now;
  }
}

class RecordingRandom implements BehaviorRandom {
  public readonly reseeds: bigint[] = [];
  private index = 0;

  public constructor(private readonly values: readonly number[]) {}

  public reseed(seed: bigint): void {
    this.reseeds.push(seed);
    this.index = 0;
  }

  public next(): number {
    const value = this.values[this.index % Math.max(this.values.length, 1)] ?? 0;
    this.index += 1;
    return value;
  }
}

function createHarness(input: {
  definitions?: readonly BehaviorDefinition[];
  random?: BehaviorRandom;
  trace?: DecisionTrace;
  unavailable?: ReadonlySet<MotionId>;
} = {}) {
  const clock = new FakeClock();
  const random = input.random ?? new SeededBehaviorRandom(0n);
  const presentations: BehaviorPresentation[] = [];
  const physiology: Array<{ frame: { blinkWeight: number; vowelWeight: number }; attention: BehaviorPresentation["attention"] }> = [];
  const plays: Array<{
    request: { motion: MotionId; generation: number };
    completion: (result: "finished" | "unavailable") => void;
  }> = [];
  const cancelFullBody = vi.fn();
  const sink: BehaviorSink = {
    applyPresentation: (presentation) => presentations.push(presentation),
    applyPhysiology: (frame, attention) => physiology.push({ frame, attention }),
    playFullBody: (request, completion) => plays.push({ request, completion }),
    cancelFullBody,
  };
  const completed: bigint[] = [];
  const director = new BehaviorDirector(
    sink,
    new AttentionController(),
    {
      clock,
      random,
      definitions: input.definitions,
      isMotionAvailable: (id) => !input.unavailable?.has(id),
      trace: input.trace,
    },
    (sequence) => completed.push(sequence),
  );
  return {
    advance(milliseconds: number) {
      clock.now += milliseconds;
      director.tick(milliseconds / 1_000, { blinkWeight: 0.2, vowelWeight: 0.3 });
    },
    cancelFullBody,
    clock,
    completed,
    director,
    finish(index: number, result: "finished" | "unavailable") {
      plays[index]!.completion(result);
    },
    physiology,
    plays,
    presentations,
    random,
  };
}

function seededSequence(seed: bigint): readonly MotionId[] {
  const harness = createHarness({ random: new SeededBehaviorRandom(seed) });
  harness.director.setSnapshot(snapshot(1n, {
    temperament: { ...temperament, seed },
  }));
  harness.director.dispatchEvent(event(1n, "normal", "requestArrived"));
  harness.advance(350);
  harness.finish(0, "finished");
  harness.advance(3_000);
  harness.director.dispatchEvent(explicitEvent(2n, "normal", "arms"));
  harness.advance(350);
  return harness.plays.map(({ request }) => request.motion);
}

function definition(id: BehaviorId): BehaviorDefinition {
  return BEHAVIOR_DEFINITIONS.find((candidate) => candidate.id === id)!;
}

function only(...ids: readonly BehaviorId[]): readonly BehaviorDefinition[] {
  return ids.map(definition);
}

function cloneDefinition(
  id: BehaviorId,
  overrides: Partial<BehaviorDefinition>,
): BehaviorDefinition {
  return { ...definition(id), ...overrides };
}

function snapshot(
  revision: bigint,
  overrides: Partial<CharacterSnapshot> = {},
): CharacterSnapshot {
  return {
    protocolVersion: 3,
    revision,
    mode: "ready",
    isStreaming: false,
    hasActiveTool: false,
    reducedMotion: false,
    renderPolicy: "active",
    avatar: "female",
    scale: "medium",
    panelSide: "right",
    dancing: false,
    temperament,
    ...overrides,
  };
}

function event(
  sequence: bigint,
  importance: "normal" | "attention" | "critical",
  kind: "requestArrived" | "turnInterrupted" | "turnFailed",
): CharacterEvent {
  return { protocolVersion: 3, sequence, importance, kind };
}

function completionEvent(
  sequence: bigint,
  importance: "normal" | "attention" | "critical",
  completion: "external" | "standard" | "celebrationArms" | "celebrationSnake",
): CharacterEvent {
  return { protocolVersion: 3, sequence, importance, kind: "turnCompleted", completion };
}

function explicitEvent(
  sequence: bigint,
  importance: "normal" | "attention" | "critical",
  dance: "arms" | "snake",
): CharacterEvent {
  return { protocolVersion: 3, sequence, importance, kind: "explicitCelebration", dance };
}
