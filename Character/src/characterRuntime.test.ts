import { describe, expect, it, vi } from "vitest";

import type { PhysiologyFrame } from "./ambientScheduler";
import { AttentionController } from "./attentionController";
import { BEHAVIOR_DEFINITIONS } from "./behaviorDefinitions";
import {
  BehaviorDirector,
  type BehaviorClock,
  type BehaviorSink,
} from "./behaviorDirector";
import type {
  CharacterAvatar,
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

  it("forwards a direct-interaction edge once and replays only its pointer position", async () => {
    const harness = createHarness();
    await harness.runtime.setSnapshot(rawSnapshot("1"));

    expect(harness.runtime.setPointer({
      x: 0.05,
      y: 0.9,
      directInteraction: true,
    })).toBe(true);
    expect(harness.director.pointerObservations.at(-1)).toEqual({
      pointer: { x: 0.05, y: 0.9 },
      directInteraction: true,
    });

    await harness.runtime.setSnapshot(rawSnapshot("2"));
    expect(harness.director.pointerObservations.at(-1)).toEqual({
      pointer: { x: 0.05, y: 0.9 },
      directInteraction: false,
    });
  });

  it("reconciles a stale successful avatar switch back to the latest authoritative snapshot", async () => {
    const maleSwitch = deferred<void>();
    const controlled = createControlledPlayback(async (avatar) => {
      if (avatar === "male") {
        await maleSwitch.promise;
      }
    });
    const harness = createHarness({ runtimePlayback: controlled.playback });
    await harness.runtime.setSnapshot(rawSnapshot("1", { avatar: "female" }));

    const stale = harness.runtime.setSnapshot(rawSnapshot("2", { avatar: "male" }));
    await vi.waitFor(() => {
      expect(controlled.playback.switchAvatar).toHaveBeenCalledWith("male");
    });
    const latest = harness.runtime.setSnapshot(rawSnapshot("3", { avatar: "female" }));
    maleSwitch.resolve();

    await expect(Promise.all([stale, latest])).resolves.toEqual([true, true]);
    expect(controlled.currentAvatar()).toBe("female");
    expect(controlled.playback.switchAvatar.mock.calls.map(([avatar]) => avatar)).toEqual([
      "male",
      "female",
    ]);
    expect(harness.director.snapshots.map(({ revision }) => revision)).toEqual([1n, 3n]);
  });

  it("ignores a stale avatar-switch failure once a newer snapshot restores the current avatar", async () => {
    const maleSwitch = deferred<void>();
    const controlled = createControlledPlayback(async (avatar) => {
      if (avatar === "male") {
        await maleSwitch.promise;
      }
    });
    const harness = createHarness({ runtimePlayback: controlled.playback });
    await harness.runtime.setSnapshot(rawSnapshot("1", { avatar: "female" }));

    const stale = harness.runtime.setSnapshot(rawSnapshot("2", { avatar: "male" }));
    await vi.waitFor(() => {
      expect(controlled.playback.switchAvatar).toHaveBeenCalledWith("male");
    });
    const latest = harness.runtime.setSnapshot(rawSnapshot("3", { avatar: "female" }));
    maleSwitch.reject(new Error("stale male load failed"));

    await expect(Promise.all([stale, latest])).resolves.toEqual([true, true]);
    expect(controlled.currentAvatar()).toBe("female");
    expect(harness.native.mock.calls.filter(([callback]) => callback === "loadFailed")).toEqual([]);
    expect(harness.director.snapshots.map(({ revision }) => revision)).toEqual([1n, 3n]);
  });

  it("reports an initial avatar load failure as fatal", async () => {
    const playback = createFailingPlayback({ initialize: "initial model failed" });
    const harness = createHarness({ runtimePlayback: playback });

    await expect(harness.runtime.setSnapshot(rawSnapshot("1"))).resolves.toBe(false);

    expect(harness.native).toHaveBeenCalledWith("loadFailed", "initial model failed");
    expect(harness.director.snapshots).toEqual([]);
  });

  it("keeps a valid avatar after replacement failure and bounds retries until the request changes", async () => {
    const playback = createFailingPlayback({ switchAvatar: "replacement failed" });
    const harness = createHarness({ runtimePlayback: playback });
    await harness.runtime.setSnapshot(rawSnapshot("1", { avatar: "female" }));

    await expect(
      harness.runtime.setSnapshot(rawSnapshot("2", { avatar: "male" })),
    ).resolves.toBe(true);
    await expect(
      harness.runtime.setSnapshot(rawSnapshot("3", { avatar: "male" })),
    ).resolves.toBe(true);

    expect(playback.switchAvatar).toHaveBeenCalledTimes(1);
    expect(harness.native).not.toHaveBeenCalledWith(
      "loadFailed",
      expect.anything(),
    );
    expect(harness.director.snapshots.map(({ revision }) => revision)).toEqual([
      1n,
      2n,
      3n,
    ]);

    await expect(
      harness.runtime.setSnapshot(rawSnapshot("4", { avatar: "female" })),
    ).resolves.toBe(true);
    await expect(
      harness.runtime.setSnapshot(rawSnapshot("5", { avatar: "male" })),
    ).resolves.toBe(true);
    expect(playback.switchAvatar).toHaveBeenCalledTimes(2);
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

  it("binds context replay permission to the exact restored revision", async () => {
    const harness = createHarness();
    await harness.runtime.setSnapshot(rawSnapshot("7"));
    harness.view.canvas.dispatchEvent(new Event("webglcontextrestored"));

    await expect(harness.runtime.setSnapshot(rawSnapshot("8"))).resolves.toBe(true);
    await expect(harness.runtime.setSnapshot(rawSnapshot("8"))).resolves.toBe(false);

    expect(harness.director.snapshots.map(({ revision }) => revision)).toEqual([7n, 8n]);
    expect(harness.director.replays).toEqual([]);
  });

  it("cancels a one-shot invalidated by an avatar snapshot so later events can run", async () => {
    const reactions: Array<{
      request: { motion: string; generation: number };
      completion: (result: "finished" | "unavailable") => void;
    }> = [];
    const completed: bigint[] = [];
    const cancelFullBody = vi.fn();
    const clock: BehaviorClock & { now: number } = {
      now: 0,
      nowMilliseconds() { return this.now; },
    };
    const sink: BehaviorSink = {
      applyPresentation: vi.fn(),
      applyPhysiology: vi.fn(),
      cancelFullBody,
      playFullBody: (request, completion) => {
        reactions.push({ request, completion });
      },
    };
    const acknowledge = BEHAVIOR_DEFINITIONS.find(({ id }) => id === "acknowledge")!;
    const recover = BEHAVIOR_DEFINITIONS.find(({ id }) => id === "recover")!;
    const director = new BehaviorDirector(
      sink,
      new AttentionController(),
      {
        clock,
        random: { reseed: vi.fn(), next: () => 0 },
        definitions: [
          BEHAVIOR_DEFINITIONS.find(({ id }) => id === "quietPresence")!,
          { ...acknowledge, motions: ["nod"] },
          { ...recover, motions: ["head_shake"] },
        ],
        isMotionAvailable: () => true,
      },
      (sequence) => completed.push(sequence),
    );
    const harness = createHarness({ runtimeDirector: director });
    await harness.runtime.setSnapshot(rawSnapshot("1", { avatar: "female" }));
    expect(harness.runtime.dispatchEvent(rawEvent("1", "requestArrived"))).toBe(true);
    clock.now += 350;
    director.tick(0.35, { blinkWeight: 0, vowelWeight: 0 });

    await harness.runtime.setSnapshot(rawSnapshot("2", { avatar: "male" }));
    expect(cancelFullBody).toHaveBeenCalledOnce();
    expect(harness.runtime.dispatchEvent(rawEvent("2", "turnFailed"))).toBe(true);
    clock.now += 350;
    director.tick(0.35, { blinkWeight: 0, vowelWeight: 0 });
    expect(reactions.map(({ request }) => request.motion)).toEqual(["nod", "head_shake"]);

    reactions[0]?.completion("finished");
    expect(completed).toEqual([]);
    reactions[1]?.completion("finished");
    expect(completed).toEqual([2n]);
  });

  it("pauses while the page is hidden and resets spring bones on resume", async () => {
    const clock = { now: 0, nowMilliseconds: () => clock.now };
    const harness = createHarness({ frameClock: clock });
    await harness.runtime.setSnapshot(rawSnapshot("1"));
    const resetsBefore = harness.playback.resetSpringBones.mock.calls.length;

    clock.now = 2_000;
    harness.page.hidden = true;
    harness.page.dispatchEvent(new Event("visibilitychange"));
    harness.page.dispatchEvent(new Event("visibilitychange"));
    expect(harness.runtime.framesPerSecond).toBe(0);
    clock.now = 122_000;
    harness.page.hidden = false;
    harness.page.dispatchEvent(new Event("visibilitychange"));
    harness.page.dispatchEvent(new Event("visibilitychange"));

    expect(harness.runtime.framesPerSecond).toBeGreaterThan(0);
    expect(harness.playback.resetSpringBones.mock.calls.length).toBe(resetsBefore + 1);
    expect(harness.ambient.reset).toHaveBeenCalledTimes(2);
    expect(harness.director.suspend.mock.calls).toEqual([[2_000]]);
    expect(harness.director.resume.mock.calls).toEqual([[0], [122_000]]);
  });

  it.each([
    ["ready", { mode: "ready", isStreaming: false }, 0.35],
    ["working", { mode: "working", isStreaming: false }, 0.85],
    ["streaming", { mode: "ready", isStreaming: true }, 0.85],
  ])(
    "does not treat active-policy %s lifecycle suspension as visible quiet",
    async (_label, snapshotOverrides, engagementTarget) => {
      const clock: BehaviorClock & { now: number } = {
        now: 0,
        nowMilliseconds() { return this.now; },
      };
      const completions: Array<(result: "finished" | "unavailable") => void> = [];
      const acknowledge = BEHAVIOR_DEFINITIONS.find(({ id }) => id === "acknowledge")!;
      const director = new BehaviorDirector(
        {
          applyPresentation: vi.fn(),
          applyPhysiology: vi.fn(),
          cancelFullBody: vi.fn(),
          playFullBody: (_request, completion) => completions.push(completion),
        },
        new AttentionController(),
        {
          clock,
          random: { reseed: vi.fn(), next: () => 0 },
          definitions: [
            BEHAVIOR_DEFINITIONS.find(({ id }) => id === "quietPresence")!,
            {
              ...acknowledge,
              motions: ["nod"],
              effects: {
                energy: -0.1,
                restlessness: -0.1,
                engagement: 0.1,
                valence: 0.4,
              },
            },
          ],
          isMotionAvailable: () => true,
        },
      );
      const harness = createHarness({ frameClock: clock, runtimeDirector: director });
      await harness.runtime.setSnapshot(rawSnapshot("1", {
        ...snapshotOverrides,
        renderPolicy: "active",
      }));
      expect(harness.runtime.dispatchEvent(rawEvent("1", "requestArrived"))).toBe(true);
      clock.now = 350;
      director.tick(0.35, { blinkWeight: 0, vowelWeight: 0 });
      expect(completions).toHaveLength(1);
      completions[0]!("finished");
      const beforeSuspend = director.lifeState;
      expect(beforeSuspend.energy).toBeCloseTo(0.455, 10);
      expect(beforeSuspend.restlessness).toBeCloseTo(0.05, 10);

      clock.now = 1_000;
      harness.page.hidden = true;
      harness.page.dispatchEvent(new Event("visibilitychange"));
      harness.page.dispatchEvent(new Event("visibilitychange"));
      clock.now = 121_000;
      harness.page.hidden = false;
      harness.page.dispatchEvent(new Event("visibilitychange"));
      harness.page.dispatchEvent(new Event("visibilitychange"));
      const afterResume = director.lifeState;

      expect({
        energy: afterResume.energy,
        restlessness: afterResume.restlessness,
      }).toEqual({
        energy: beforeSuspend.energy,
        restlessness: beforeSuspend.restlessness,
      });
      expect(afterResume.engagement).toBeCloseTo(
        engagementTarget +
          (beforeSuspend.engagement - engagementTarget) * Math.exp(-0.2 * 60),
        10,
      );
      expect(afterResume.valence).toBeCloseTo(
        beforeSuspend.valence * Math.exp(-0.04 * 60),
        10,
      );
    },
  );

  it("resets ambient phases once when a WebGL context is restored", async () => {
    const harness = createHarness();
    await harness.runtime.setSnapshot(rawSnapshot("1"));
    const resetsBefore = harness.ambient.reset.mock.calls.length;

    harness.view.canvas.dispatchEvent(new Event("webglcontextlost", { cancelable: true }));
    harness.view.canvas.dispatchEvent(new Event("webglcontextrestored"));

    expect(harness.ambient.reset).toHaveBeenCalledTimes(resetsBefore + 1);
  });

  it("starts a fresh frame burst for each actual animation transition", async () => {
    const clock = { now: 0, nowMilliseconds: () => clock.now };
    const director = new FakeDirector();
    const harness = createHarness({
      frameClock: clock,
      runtimeDirector: director,
    });
    await harness.runtime.setSnapshot(
      rawSnapshot("1", { renderPolicy: "idle" }),
    );
    clock.now = 1_000;
    expect(harness.runtime.framesPerSecond).toBe(15);

    director.activeBehavior = true;
    harness.runtime.noteAnimationTransition();
    expect(harness.runtime.framesPerSecond).toBe(60);
    clock.now = 2_000;
    expect(harness.runtime.framesPerSecond).toBe(30);

    director.activeBehavior = false;
    expect(harness.runtime.framesPerSecond).toBe(15);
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

function createHarness(options: {
  deferInitialization?: boolean;
  frameClock?: { nowMilliseconds(): number };
  runtimeDirector?: RuntimeDirector;
  runtimePlayback?: RuntimePlayback;
} = {}) {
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
    director: options.runtimeDirector ?? director,
    frameClock: options.frameClock,
    nativeNotify: native,
    page,
    playback: options.runtimePlayback ?? playback,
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

function createControlledPlayback(
  beforeSwitch: (avatar: CharacterAvatar) => Promise<void>,
) {
  let currentAvatar: CharacterAvatar | null = null;
  const playback = {
    dispose: vi.fn(),
    initialize: vi.fn(async (avatar: CharacterAvatar) => {
      currentAvatar = avatar;
      return "applied" as const;
    }),
    resetSpringBones: vi.fn(),
    switchAvatar: vi.fn(async (avatar: CharacterAvatar) => {
      await beforeSwitch(avatar);
      currentAvatar = avatar;
      return "applied" as const;
    }),
    update: vi.fn(),
  } satisfies RuntimePlayback;
  return {
    currentAvatar: () => currentAvatar,
    playback,
  };
}

function createFailingPlayback(failures: {
  initialize?: string;
  switchAvatar?: string;
}): RuntimePlayback & {
  initialize: ReturnType<typeof vi.fn>;
  switchAvatar: ReturnType<typeof vi.fn>;
} {
  return {
    dispose: vi.fn(),
    initialize: vi.fn(async () => {
      if (failures.initialize !== undefined) {
        throw new Error(failures.initialize);
      }
      return "applied" as const;
    }),
    resetSpringBones: vi.fn(),
    switchAvatar: vi.fn(async () => {
      if (failures.switchAvatar !== undefined) {
        throw new Error(failures.switchAvatar);
      }
      return "applied" as const;
    }),
    update: vi.fn(),
  };
}

function deferred<T>() {
  let resolve!: (value: T | PromiseLike<T>) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((resolvePromise, rejectPromise) => {
    resolve = resolvePromise;
    reject = rejectPromise;
  });
  return { promise, reject, resolve };
}

class FakeDirector implements RuntimeDirector {
  public snapshots: CharacterSnapshot[] = [];
  public replays: CharacterSnapshot[] = [];
  public events: CharacterEvent[] = [];
  public pointers: Array<NormalizedPointer | null> = [];
  public pointerObservations: Array<{
    pointer: NormalizedPointer | null;
    directInteraction: boolean;
  }> = [];
  public dispose = vi.fn();
  public resume = vi.fn();
  public suspend = vi.fn();
  public activeBehavior = false;

  public get hasActiveBehavior(): boolean {
    return this.activeBehavior;
  }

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

  public setPointer(
    pointer: NormalizedPointer | null,
    directInteraction = false,
  ): void {
    this.pointers.push(pointer);
    this.pointerObservations.push({ pointer, directInteraction });
  }

  public tick(_delta: number, _physiology: PhysiologyFrame): void {}
}

class FakeAmbient implements RuntimeAmbient {
  public configure = vi.fn();
  public dispose = vi.fn();
  public reset = vi.fn();
  public tick = vi.fn((): PhysiologyFrame => ({
    blinkWeight: 0,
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
    protocolVersion: 3,
    revision,
    mode: "ready",
    isStreaming: false,
    hasActiveTool: false,
    reducedMotion: false,
    renderPolicy: "active",
    avatar: "female",
    scale: "medium",
    panelSide: null,
    dancing: false,
    temperament: {
      vitality: 0.41,
      curiosity: 0.47,
      sociability: 0.53,
      expressiveness: 0.59,
      seed: "7",
    },
    ...overrides,
  };
}

function rawEvent(sequence: string, kind: string): Record<string, unknown> {
  return {
    protocolVersion: 3,
    sequence,
    importance: "normal",
    kind,
  };
}
