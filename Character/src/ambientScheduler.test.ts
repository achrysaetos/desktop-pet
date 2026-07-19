import { describe, expect, it } from "vitest";

import { AmbientScheduler, type AmbientClock } from "./ambientScheduler";

describe("AmbientScheduler", () => {
  it("uses the exact blink phase timing and schedules blinks 4-8 seconds apart", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);

    expect(scheduler.tick()).toMatchObject({ blinkWeight: 0 });
    clock.now = 4_045;
    expect(scheduler.tick().blinkWeight).toBeCloseTo(0.5);
    clock.now = 4_090;
    expect(scheduler.tick().blinkWeight).toBe(1);
    clock.now = 4_120;
    expect(scheduler.tick().blinkWeight).toBe(1);
    clock.now = 4_180;
    expect(scheduler.tick().blinkWeight).toBeCloseTo(0.5);
    clock.now = 4_240;
    expect(scheduler.tick().blinkWeight).toBe(0);
    clock.now = 8_239;
    expect(scheduler.tick().blinkWeight).toBe(0);
    clock.now = 8_285;
    expect(scheduler.tick().blinkWeight).toBeCloseTo(0.5);
  });

  it("emits exactly physiology keys and never owns unattended gaze", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);

    expect(scheduler.tick()).toEqual({ blinkWeight: 0, vowelWeight: 0 });
    expect("unattendedGaze" in scheduler.tick()).toBe(false);
  });

  it("emits bounded speech vowel pulses only while speaking", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0.5);

    expect(scheduler.tick().vowelWeight).toBe(0);
    scheduler.configure({ reducedMotion: false, speaking: true });
    expect(scheduler.tick().vowelWeight).toBeCloseTo(0.225);
    scheduler.configure({ reducedMotion: false, speaking: false });
    expect(scheduler.tick().vowelWeight).toBe(0);
  });

  it("resets active phases to neutral and reschedules from the current clock", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);

    clock.now = 4_090;
    expect(scheduler.tick().blinkWeight).toBe(1);

    scheduler.reset();
    expect(scheduler.tick()).toEqual({ blinkWeight: 0, vowelWeight: 0 });
    clock.now = 8_089;
    expect(scheduler.tick().blinkWeight).toBe(0);
    clock.now = 8_135;
    expect(scheduler.tick().blinkWeight).toBeCloseTo(0.5);
  });

  it("stops all ambient output after disposal", () => {
    const clock = fakeClock();
    const scheduler = new AmbientScheduler(clock, () => 0);
    scheduler.dispose();
    clock.now = 8_100;

    expect(scheduler.tick()).toEqual({ blinkWeight: 0, vowelWeight: 0 });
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
