import { describe, expect, it, vi } from "vitest";

import {
  AdaptiveFrameScheduler,
  type AnimationFrameDriver,
} from "./frameScheduler";

class FakeDriver implements AnimationFrameDriver {
  private nextID = 1;
  private readonly callbacks = new Map<number, FrameRequestCallback>();

  public get pending(): number {
    return this.callbacks.size;
  }

  public request(callback: FrameRequestCallback): number {
    const id = this.nextID++;
    this.callbacks.set(id, callback);
    return id;
  }

  public cancel(id: number): void {
    this.callbacks.delete(id);
  }

  public fire(timestamp: number): void {
    const entry = this.callbacks.entries().next().value as
      | [number, FrameRequestCallback]
      | undefined;
    if (entry === undefined) {
      return;
    }
    this.callbacks.delete(entry[0]);
    entry[1](timestamp);
  }
}

describe("AdaptiveFrameScheduler", () => {
  it("paces at 30 FPS, caps deltas, and resumes with zero delta", () => {
    const driver = new FakeDriver();
    const frame = vi.fn();
    const scheduler = new AdaptiveFrameScheduler(driver);
    scheduler.start(frame);

    driver.fire(0);
    driver.fire(16);
    driver.fire(34);
    expect(frame.mock.calls).toEqual([[0], [0.034]]);

    const stoppedMetrics = scheduler.metrics;
    scheduler.setNativeVisible(false);
    expect(driver.pending).toBe(0);
    driver.fire(1_000);
    expect(scheduler.metrics).toEqual(stoppedMetrics);
    scheduler.setNativeVisible(true);
    driver.fire(5_000);
    driver.fire(5_200);

    expect(frame.mock.calls.slice(-2)).toEqual([[0], [0.1]]);
  });

  it("paces at 20 FPS under Reduce Motion", () => {
    const driver = new FakeDriver();
    const frame = vi.fn();
    const scheduler = new AdaptiveFrameScheduler(driver);
    scheduler.setReduceMotion(true);
    scheduler.start(frame);

    driver.fire(0);
    driver.fire(49);
    driver.fire(50);

    expect(frame.mock.calls).toEqual([[0], [0.05]]);
  });

  it("boosts direct interaction to 60 FPS for one second", () => {
    const driver = new FakeDriver();
    const frame = vi.fn();
    const scheduler = new AdaptiveFrameScheduler(driver);
    scheduler.noteInteraction(0);
    scheduler.start(frame);

    driver.fire(0);
    driver.fire(17);
    driver.fire(33);
    driver.fire(50);

    expect(frame.mock.calls).toEqual([[0], [0.017], [0.033]]);
    expect(scheduler.metrics.renderedFrames).toBe(3);
    expect(scheduler.metrics.skippedFrames).toBe(1);
  });

  it("stops for composed document/native/context visibility", () => {
    const driver = new FakeDriver();
    const scheduler = new AdaptiveFrameScheduler(driver);
    scheduler.start(() => undefined);
    expect(driver.pending).toBe(1);

    scheduler.setDocumentVisible(false);
    expect(driver.pending).toBe(0);
    scheduler.setDocumentVisible(true);
    expect(driver.pending).toBe(1);
    scheduler.setContextAvailable(false);
    expect(driver.pending).toBe(0);
    expect(scheduler.metrics.contextLosses).toBe(1);
    scheduler.setContextAvailable(true);
    scheduler.setNativeVisible(false);
    expect(driver.pending).toBe(0);
  });
});
