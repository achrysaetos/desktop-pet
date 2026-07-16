import { describe, expect, it, vi } from "vitest";

import type { AmbientFrame } from "./ambientScheduler";
import type {
  CharacterEvent,
  CharacterSnapshot,
  NormalizedPointer,
} from "./protocol";
import {
  ProductionCharacterRuntime,
  type RuntimeAmbient,
  type RuntimeDirector,
  type RuntimePlayback,
  type RuntimeView,
} from "./characterRuntime";

describe("ProductionCharacterRuntime", () => {
  it("keeps only the latest snapshot, pointer, and pending event while loading", async () => {
    const harness = createHarness({ deferInitialization: true });
    const first = harness.runtime.setSnapshot(rawSnapshot("1", { avatar: "female" }));
    const second = harness.runtime.setSnapshot(rawSnapshot("2", { avatar: "male" }));

    expect(harness.runtime.setPointer({ x: 0.1, y: 0.2 })).toBe(true);
    expect(harness.runtime.setPointer({ x: 0.8, y: 0.9 })).toBe(true);
    expect(harness.runtime.dispatchEvent(rawEvent("1", "requestArrived"))).toBe(true);
    expect(harness.runtime.dispatchEvent(rawEvent("2", "turnFailed"))).toBe(true);
    harness.resolveInitialization();

    await expect(first).resolves.toBe(true);
    await expect(second).resolves.toBe(true);
    expect(harness.director.snapshots.map(({ revision }) => revision)).toEqual([2n]);
    expect(harness.director.pointers.at(-1)).toEqual({ x: 0.8, y: 0.9 });
    expect(harness.director.events.map(({ sequence }) => sequence)).toEqual([2n]);
    expect(harness.playback.switchAvatar).toHaveBeenCalledWith("male");
  });

  it("rejects malformed, duplicate, and stale protocol values", async () => {
    const harness = createHarness();

    await expect(harness.runtime.setSnapshot(rawSnapshot("5"))).resolves.toBe(true);
    await expect(harness.runtime.setSnapshot(rawSnapshot("5"))).resolves.toBe(false);
    await expect(harness.runtime.setSnapshot(rawSnapshot("4"))).resolves.toBe(false);
    await expect(harness.runtime.setSnapshot({ ...rawSnapshot("6"), task: "secret" })).resolves.toBe(false);
    expect(harness.runtime.dispatchEvent(rawEvent("8", "requestArrived"))).toBe(true);
    expect(harness.runtime.dispatchEvent(rawEvent("8", "turnFailed"))).toBe(false);
    expect(harness.runtime.dispatchEvent(rawEvent("7", "turnFailed"))).toBe(false);
    expect(harness.runtime.setPointer({ x: Number.NaN, y: 0.5 })).toBe(false);
  });

  it("stops on context loss and permits exactly one same-revision replay after restore", async () => {
    const harness = createHarness();
    await harness.runtime.setSnapshot(rawSnapshot("7"));
    expect(harness.runtime.dispatchEvent(rawEvent("9", "requestArrived"))).toBe(true);
    const lost = new Event("webglcontextlost", { cancelable: true });

    harness.view.canvas.dispatchEvent(lost);
    expect(lost.defaultPrevented).toBe(true);
    expect(harness.native).toHaveBeenCalledWith("contextLost");
    expect(harness.runtime.framesPerSecond).toBe(0);
    harness.view.canvas.dispatchEvent(new Event("webglcontextrestored"));

    expect(harness.view.reframe).toHaveBeenCalledOnce();
    expect(harness.playback.resetSpringBones).toHaveBeenCalled();
    expect(harness.native).toHaveBeenCalledWith("contextRestored");
    await expect(harness.runtime.setSnapshot(rawSnapshot("7"))).resolves.toBe(true);
    await expect(harness.runtime.setSnapshot(rawSnapshot("7"))).resolves.toBe(false);
    expect(harness.director.replays).toHaveLength(1);
    expect(harness.runtime.dispatchEvent(rawEvent("9", "turnFailed"))).toBe(false);
    expect(harness.runtime.dispatchEvent(rawEvent("10", "turnFailed"))).toBe(true);
  });

  it("pauses while the page is hidden and resets spring bones on resume", async () => {
    const harness = createHarness();
    await harness.runtime.setSnapshot(rawSnapshot("1"));
    const resetsBefore = harness.playback.resetSpringBones.mock.calls.length;

    harness.page.hidden = true;
    harness.page.dispatchEvent(new Event("visibilitychange"));
    expect(harness.runtime.framesPerSecond).toBe(0);
    harness.page.hidden = false;
    harness.page.dispatchEvent(new Event("visibilitychange"));

    expect(harness.runtime.framesPerSecond).toBeGreaterThan(0);
    expect(harness.playback.resetSpringBones.mock.calls.length).toBe(resetsBefore + 1);
  });

  it("disposes all owned resources and listeners exactly once", async () => {
    const harness = createHarness();
    await harness.runtime.setSnapshot(rawSnapshot("1"));

    harness.runtime.dispose();
    harness.runtime.dispose();
    harness.view.canvas.dispatchEvent(new Event("webglcontextlost", { cancelable: true }));

    expect(harness.director.dispose).toHaveBeenCalledOnce();
    expect(harness.ambient.dispose).toHaveBeenCalledOnce();
    expect(harness.playback.dispose).toHaveBeenCalledOnce();
    expect(harness.view.dispose).toHaveBeenCalledOnce();
    expect(harness.native).not.toHaveBeenCalledWith("contextLost");
    expect(harness.runtime.setPointer(null)).toBe(false);
  });
});

function createHarness(options: { deferInitialization?: boolean } = {}) {
  const director = new FakeDirector();
  const ambient = new FakeAmbient();
  const view: RuntimeView & { canvas: EventTarget } = {
    canvas: new EventTarget(),
    dispose: vi.fn(),
    reframe: vi.fn(),
    render: vi.fn(),
    setScale: vi.fn(),
  };
  const page = new FakeVisibilitySource();
  const native = vi.fn();
  let resolveInitialization: () => void = () => undefined;
  let initialization: Promise<void> = Promise.resolve();
  if (options.deferInitialization === true) {
    initialization = new Promise<void>((resolve) => {
      resolveInitialization = resolve;
    });
  }
  const playback = {
    dispose: vi.fn(),
    initialize: vi.fn(async () => {
      await initialization;
      return "applied" as const;
    }),
    resetSpringBones: vi.fn(),
    switchAvatar: vi.fn(async () => "applied" as const),
    update: vi.fn(),
  } satisfies RuntimePlayback;
  const runtime = new ProductionCharacterRuntime({
    ambient,
    director,
    nativeNotify: native,
    page,
    playback,
    view,
  });
  return {
    ambient,
    director,
    native,
    page,
    playback,
    resolveInitialization,
    runtime,
    view,
  };
}

class FakeDirector implements RuntimeDirector {
  public snapshots: CharacterSnapshot[] = [];
  public replays: CharacterSnapshot[] = [];
  public events: CharacterEvent[] = [];
  public pointers: Array<NormalizedPointer | null> = [];
  public dispose = vi.fn();

  public setSnapshot(snapshot: CharacterSnapshot): boolean {
    this.snapshots.push(snapshot);
    return true;
  }

  public replaySnapshot(snapshot: CharacterSnapshot): boolean {
    this.replays.push(snapshot);
    return true;
  }

  public dispatchEvent(event: CharacterEvent): boolean {
    this.events.push(event);
    return true;
  }

  public setPointer(pointer: NormalizedPointer | null): void {
    this.pointers.push(pointer);
  }

  public tick(_delta: number, _ambient: AmbientFrame): void {}
}

class FakeAmbient implements RuntimeAmbient {
  public configure = vi.fn();
  public dispose = vi.fn();
  public tick = vi.fn((): AmbientFrame => ({
    blinkWeight: 0,
    unattendedGaze: null,
    vowelWeight: 0,
  }));
}

class FakeVisibilitySource extends EventTarget {
  public hidden = false;
}

function rawSnapshot(
  revision: string,
  overrides: Record<string, unknown> = {},
): Record<string, unknown> {
  return {
    protocolVersion: 1,
    revision,
    mode: "ready",
    isStreaming: false,
    hasActiveTool: false,
    reducedMotion: false,
    renderPolicy: "active",
    avatar: "female",
    scale: "medium",
    panelSide: null,
    ...overrides,
  };
}

function rawEvent(sequence: string, kind: string): Record<string, unknown> {
  return {
    protocolVersion: 1,
    sequence,
    importance: "normal",
    kind,
  };
}
