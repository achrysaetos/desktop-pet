import { describe, expect, it, vi } from "vitest";

import { AmbientScheduler, type AmbientClock } from "./ambientScheduler";
import { BehaviorTuning } from "./behaviorTuning";

describe("AmbientScheduler", () => {
  it("uses the bounded natural blink interval and exact blink phases", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);

    expect(scheduler.tick()).toEqual({ blinkWeight: 0, vowelWeight: 0 });
    clock.now = BehaviorTuning.physiology.blinkMinimumMilliseconds +
      BehaviorTuning.physiology.blinkAttackMilliseconds / 2;
    expect(scheduler.tick().blinkWeight).toBeCloseTo(0.5);
    clock.now = BehaviorTuning.physiology.blinkMinimumMilliseconds +
      BehaviorTuning.physiology.blinkAttackMilliseconds;
    expect(scheduler.tick().blinkWeight).toBe(1);
    clock.now = BehaviorTuning.physiology.blinkMinimumMilliseconds +
      BehaviorTuning.physiology.blinkAttackMilliseconds +
      BehaviorTuning.physiology.blinkHoldMilliseconds;
    expect(scheduler.tick().blinkWeight).toBe(1);
    clock.now = BehaviorTuning.physiology.blinkMinimumMilliseconds +
      BehaviorTuning.physiology.blinkAttackMilliseconds +
      BehaviorTuning.physiology.blinkHoldMilliseconds +
      BehaviorTuning.physiology.blinkDecayMilliseconds / 2;
    expect(scheduler.tick().blinkWeight).toBeCloseTo(0.5);
    clock.now = BehaviorTuning.physiology.blinkMinimumMilliseconds +
      BehaviorTuning.physiology.blinkAttackMilliseconds +
      BehaviorTuning.physiology.blinkHoldMilliseconds +
      BehaviorTuning.physiology.blinkDecayMilliseconds;
    expect(scheduler.tick().blinkWeight).toBe(0);
  });

  it("samples each held speech target only at its 120-250 ms boundary", () => {
    const clock = fakeClock();
    const random = vi.fn(() => 0);
    const scheduler = new AmbientScheduler(clock, random);
    expect(random).toHaveBeenCalledTimes(1); // initial blink deadline

    scheduler.configure({ speaking: true });
    expect(random).toHaveBeenCalledTimes(3); // target weight and duration
    clock.now = 119;
    scheduler.tick();
    expect(random).toHaveBeenCalledTimes(3);

    clock.now = 120;
    scheduler.tick();
    expect(random).toHaveBeenCalledTimes(5);
  });

  it("does not resample when an equivalent configuration is repeated", () => {
    const clock = fakeClock();
    const random = vi.fn(() => 0);
    const scheduler = new AmbientScheduler(clock, random);
    scheduler.configure({ speaking: true });
    expect(random).toHaveBeenCalledTimes(3);

    clock.now = 60;
    scheduler.configure({ speaking: true });
    expect(random).toHaveBeenCalledTimes(3);
  });

  it("bounds speaking targets and approaches them with the 80 ms attack", () => {
    const clock = fakeClock();
    const minimum = new AmbientScheduler(clock, () => 0);
    minimum.configure({ speaking: true });
    clock.now = 80;
    expect(minimum.tick().vowelWeight).toBeCloseTo(
      BehaviorTuning.physiology.mouthWeightMinimum * (1 - Math.exp(-1)),
    );

    const maximumClock = fakeClock();
    const maximum = new AmbientScheduler(maximumClock, () => 1);
    maximum.configure({ speaking: true });
    maximumClock.now = 80;
    expect(maximum.tick().vowelWeight).toBeCloseTo(
      BehaviorTuning.physiology.mouthWeightMaximum * (1 - Math.exp(-1)),
    );
  });

  it("decays smoothly to zero with the 140 ms time constant after speech ends", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);
    scheduler.configure({ speaking: true });
    clock.now = 80;
    const speakingWeight = scheduler.tick().vowelWeight;

    scheduler.configure({ speaking: false });
    expect(scheduler.tick().vowelWeight).toBeCloseTo(speakingWeight);
    clock.now += BehaviorTuning.physiology.mouthDecayMilliseconds;
    expect(scheduler.tick().vowelWeight).toBeCloseTo(speakingWeight * Math.exp(-1));
  });

  it("advances speech to the stop time before applying decay", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);
    scheduler.configure({ speaking: true });
    clock.now = 80;
    scheduler.configure({ speaking: false });

    const weightAtStop = BehaviorTuning.physiology.mouthWeightMinimum *
      (1 - Math.exp(-1));
    expect(scheduler.tick().vowelWeight).toBeCloseTo(weightAtStop);
    clock.now += BehaviorTuning.physiology.mouthDecayMilliseconds;
    expect(scheduler.tick().vowelWeight).toBeCloseTo(weightAtStop * Math.exp(-1));
  });

  it("uses the 80 ms speaking time constant even when the next held target is lower", () => {
    const clock = fakeClock();
    const values = [0, 1, 0, 0, 0];
    const scheduler = new AmbientScheduler(clock, () => values.shift() ?? 0);
    scheduler.configure({ speaking: true });
    clock.now = 120;
    const weightAtBoundary = scheduler.tick().vowelWeight;
    clock.now = 200;

    expect(scheduler.tick().vowelWeight).toBeCloseTo(
      BehaviorTuning.physiology.mouthWeightMinimum +
        (weightAtBoundary - BehaviorTuning.physiology.mouthWeightMinimum) *
          Math.exp(-1),
    );
  });

  it("integrates held speech targets identically across coarse and fine ticks", () => {
    const randomValues = [0.5, 0, 0, 1, 0, 0.25, 0];
    const coarseClock = fakeClock();
    const fineClock = fakeClock();
    const coarseValues = [...randomValues];
    const fineValues = [...randomValues];
    const coarse = new AmbientScheduler(
      coarseClock,
      () => coarseValues.shift() ?? 0,
    );
    const fine = new AmbientScheduler(fineClock, () => fineValues.shift() ?? 0);
    coarse.configure({ speaking: true });
    fine.configure({ speaking: true });

    coarseClock.now = 300;
    const coarseWeight = coarse.tick().vowelWeight;
    for (const now of [60, 120, 180, 240, 300]) {
      fineClock.now = now;
      fine.tick();
    }

    expect(fine.tick().vowelWeight).toBeCloseTo(coarseWeight);
    expect(coarseValues).toEqual(fineValues);
  });

  it("keeps bounded blinking and speech physiology together", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);
    scheduler.configure({ speaking: true });

    clock.now = 80;
    expect(scheduler.tick().vowelWeight).toBeGreaterThan(0);
    clock.now = BehaviorTuning.physiology.blinkMinimumMilliseconds + 90;
    expect(scheduler.tick().blinkWeight).toBe(1);
  });

  it("ignores backward and non-finite clock samples without double advancing", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);
    scheduler.configure({ speaking: true });
    clock.now = 80;
    const atEighty = scheduler.tick();
    clock.now = 40;
    expect(scheduler.tick()).toEqual(atEighty);
    clock.now = Number.NaN;
    expect(scheduler.tick()).toEqual(atEighty);
    clock.now = 80;
    expect(scheduler.tick()).toEqual(atEighty);
  });

  it("optionally blinks once when semantic attention changes category", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 1);

    scheduler.noteAttentionCategory("neutral");
    expect(scheduler.tick().blinkWeight).toBe(0);
    clock.now = 1_000;
    scheduler.noteAttentionCategory("work");
    clock.now += 45;
    expect(scheduler.tick().blinkWeight).toBeCloseTo(0.5);

    scheduler.noteAttentionCategory("panel");
    clock.now += 45;
    expect(scheduler.tick().blinkWeight).toBe(1);
    clock.now += 150;
    expect(scheduler.tick().blinkWeight).toBe(0);
  });

  it("resets active phases to neutral and resamples from the current clock", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);
    scheduler.configure({ speaking: true });
    clock.now = 80;
    expect(scheduler.tick().vowelWeight).toBeGreaterThan(0);

    scheduler.reset();
    expect(scheduler.tick()).toEqual({ blinkWeight: 0, vowelWeight: 0 });
    clock.now += BehaviorTuning.physiology.blinkMinimumMilliseconds + 45;
    expect(scheduler.tick().blinkWeight).toBeCloseTo(0.5);
  });

  it("stops all ambient output after disposal", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);
    scheduler.configure({ speaking: true });
    scheduler.dispose();
    clock.now = 8_100;

    expect(scheduler.tick()).toEqual({ blinkWeight: 0, vowelWeight: 0 });
  });

  it("clamps out-of-range and non-finite random samples", () => {
    const belowClock = fakeClock();
    const below = new AmbientScheduler(belowClock, () => -10);
    below.configure({ speaking: true });
    belowClock.now = 80;

    const invalidClock = fakeClock();
    const invalid = new AmbientScheduler(invalidClock, () => Number.NaN);
    invalid.configure({ speaking: true });
    invalidClock.now = 80;

    const aboveClock = fakeClock();
    const above = new AmbientScheduler(aboveClock, () => 10);
    above.configure({ speaking: true });
    aboveClock.now = 80;

    expect(below.tick().vowelWeight).toBeCloseTo(invalid.tick().vowelWeight);
    expect(below.tick().vowelWeight).toBeCloseTo(
      BehaviorTuning.physiology.mouthWeightMinimum * (1 - Math.exp(-1)),
    );
    expect(above.tick().vowelWeight).toBeCloseTo(
      BehaviorTuning.physiology.mouthWeightMaximum * (1 - Math.exp(-1)),
    );
  });
});

function fakeClock(): AmbientClock & { now: number } {
  return {
    now: 0,
    nowMilliseconds() {
      return this.now;
    },
  };
}
