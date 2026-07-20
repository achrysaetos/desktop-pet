import { describe, expect, it, vi } from "vitest";

import type { AmbientFrame } from "./ambientScheduler";
import {
  BehaviorDirector,
  type BehaviorReaction,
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
  it("converts wall-clock freshness to one monotonic expiry at ingress", async () => {
    const monotonic = { now: 200, nowMilliseconds: () => monotonic.now };
    const wall = { now: 10_000n, nowMilliseconds: () => wall.now };
    const harness = createHarness({ frameClock: monotonic, wallClock: wall });
    await harness.runtime.setSnapshot(rawSnapshot("1", { mode: "needsInput" }));

    expect(harness.runtime.dispatchEvent(rawEvent("1", "requestArrived", {
      occurredAtMilliseconds: "8500",
    }))).toBe(true);
    expect(harness.director.eventExpiries).toEqual([200]);

    expect(harness.runtime.dispatchEvent(rawEvent("2", "requestArrived", {
      occurredAtMilliseconds: "8499",
    }))).toBe(true);
    expect(harness.runtime.dispatchEvent(rawEvent("3", "turnCompleted", {
      occurredAtMilliseconds: "6000",
      completion: "standard",
    }))).toBe(true);
    expect(harness.director.eventExpiries).toEqual([200, 200]);
    expect(harness.runtime.dispatchEvent(rawEvent("4", "turnFailed", {
      occurredAtMilliseconds: "5999",
    }))).toBe(true);
    expect(harness.runtime.dispatchEvent(rawEvent("5", "turnFailed", {
      occurredAtMilliseconds: "10001",
    }))).toBe(true);
  });

  it("retains the ingress expiry while playback hydration is delayed", async () => {
    const monotonic = { now: 1_000, nowMilliseconds: () => monotonic.now };
    const wall = { now: 10_000n, nowMilliseconds: () => wall.now };
    const harness = createHarness({
      deferInitialization: true,
      frameClock: monotonic,
      wallClock: wall,
    });
    const hydration = harness.runtime.setSnapshot(rawSnapshot("1", {
      mode: "needsApproval",
    }));

    expect(harness.runtime.dispatchEvent(rawEvent("1", "requestArrived", {
      occurredAtMilliseconds: "9000",
    }))).toBe(true);
    wall.now = 999_999n;
    monotonic.now = 1_600;
    harness.resolveInitialization();
    await hydration;

    expect(harness.director.eventExpiries).toEqual([1_500]);
  });

  it("rejects semantic ingress while the authoritative snapshot is suspended", async () => {
    const harness = createHarness({ wallClock: { nowMilliseconds: () => 1_000n } });
    await harness.runtime.setSnapshot(rawSnapshot("1", {
      mode: "needsInput",
      renderPolicy: "suspended",
    }));

    expect(harness.runtime.dispatchEvent(rawEvent("1", "requestArrived"))).toBe(true);
    expect(harness.director.events).toEqual([]);
  });

  it("acknowledges and consumes a newer event the director drops semantically", async () => {
    const harness = createHarness();
    await harness.runtime.setSnapshot(rawSnapshot("1"));
    harness.director.acceptEvents = false;

    expect(harness.runtime.dispatchEvent(rawEvent("7", "requestArrived"))).toBe(true);
    expect(harness.runtime.dispatchEvent(rawEvent("7", "requestArrived"))).toBe(false);
    expect(harness.runtime.dispatchEvent(rawEvent("6", "turnFailed"))).toBe(false);
    expect(harness.director.events.map(({ sequence }) => sequence)).toEqual([7n]);
  });

  it("sets reduced-motion playback state before initialization", async () => {
    const calls: string[] = [];
    const playback: RuntimePlayback = {
      dispose: vi.fn(),
      initialize: vi.fn(async () => {
        calls.push("initialize");
        return "applied" as const;
      }),
      resetSpringBones: vi.fn(),
      setReducedMotion: vi.fn((reduced) => calls.push(`reduced:${String(reduced)}`)),
      switchAvatar: vi.fn(async () => "applied" as const),
      update: vi.fn(),
    };
    const harness = createHarness({ runtimePlayback: playback });

    await harness.runtime.setSnapshot(rawSnapshot("1", { reducedMotion: true }));

    expect(calls).toEqual(["reduced:true", "initialize"]);
  });

  it("keeps only the latest snapshot, pointer, and pending event while loading", async () => {
    const harness = createHarness({ deferInitialization: true });
    const first = harness.runtime.setSnapshot(rawSnapshot("1", { avatar: "female" }));
    const second = harness.runtime.setSnapshot(rawSnapshot("2", { avatar: "male" }));

    expect(harness.runtime.setPointer({ x: 0.1, y: 0.2, directInteraction: false })).toBe(true);
    expect(harness.runtime.setPointer({ x: 0.8, y: 0.9, directInteraction: true })).toBe(true);
    expect(harness.runtime.dispatchEvent(rawEvent("1", "requestArrived"))).toBe(true);
    expect(harness.runtime.dispatchEvent(rawEvent("2", "turnFailed"))).toBe(true);
    harness.resolveInitialization();

    await expect(first).resolves.toBe(true);
    await expect(second).resolves.toBe(true);
    expect(harness.director.snapshots.map(({ revision }) => revision)).toEqual([2n]);
    expect(harness.director.pointers.at(-1)).toEqual({
      x: 0.8,
      y: 0.9,
      directInteraction: true,
    });
    expect(harness.director.events.map(({ sequence }) => sequence)).toEqual([2n]);
    expect(harness.playback.switchAvatar).toHaveBeenCalledWith("male");
  });

  it("preserves a pending semantic event across newer same-epoch snapshots", async () => {
    const harness = createHarness({ deferInitialization: true });
    const first = harness.runtime.setSnapshot(rawSnapshot("1"));
    expect(harness.runtime.dispatchEvent(rawEvent("8", "requestArrived"))).toBe(true);
    const second = harness.runtime.setSnapshot(rawSnapshot("2", { mode: "working" }));

    harness.resolveInitialization();

    await expect(Promise.all([first, second])).resolves.toEqual([true, true]);
    expect(harness.director.events.map(({ sequence }) => sequence)).toEqual([8n]);
  });

  it("clears epoch-bound state and accepts reset counters when the epoch advances", async () => {
    const harness = createHarness({ deferInitialization: true });
    const oldSnapshot = harness.runtime.setSnapshot(rawSnapshot("9"));
    expect(harness.runtime.setPointer({
      x: 0.2,
      y: 0.3,
      directInteraction: true,
    })).toBe(true);
    expect(harness.runtime.dispatchEvent(rawEvent("8", "turnFailed"))).toBe(true);

    const newSnapshot = harness.runtime.setSnapshot(rawSnapshot("0", {
      contextEpoch: "1",
    }));
    expect(harness.runtime.dispatchEvent(rawEvent("1", "requestArrived", {
      contextEpoch: "1",
    }))).toBe(true);
    harness.resolveInitialization();

    await expect(Promise.all([oldSnapshot, newSnapshot])).resolves.toEqual([true, true]);
    expect(harness.director.snapshots.map(({ revision, contextEpoch }) => ({
      revision,
      contextEpoch,
    }))).toEqual([{ revision: 0n, contextEpoch: 1n }]);
    expect(harness.director.events.map(({ sequence, contextEpoch }) => ({
      sequence,
      contextEpoch,
    }))).toEqual([{ sequence: 1n, contextEpoch: 1n }]);
    expect(harness.director.pointers.at(-1)).toBeNull();
  });

  it("rejects events from any epoch other than the hydrated snapshot epoch", async () => {
    const harness = createHarness();
    await harness.runtime.setSnapshot(rawSnapshot("1", { contextEpoch: "4" }));

    expect(harness.runtime.dispatchEvent(rawEvent("1", "requestArrived", {
      contextEpoch: "3",
    }))).toBe(false);
    expect(harness.runtime.dispatchEvent(rawEvent("1", "requestArrived", {
      contextEpoch: "5",
    }))).toBe(false);
    expect(harness.runtime.dispatchEvent(rawEvent("1", "exceptionalSuccess", {
      contextEpoch: "4",
    }))).toBe(true);

    expect(harness.director.events.map(({ kind }) => kind)).toEqual([
      "exceptionalSuccess",
    ]);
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
    expect(harness.runtime.setPointer({
      x: Number.NaN,
      y: 0.5,
      directInteraction: false,
    })).toBe(false);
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

  it("does not replay a delivered direct pointer after WebGL recovery", async () => {
    const harness = createHarness();
    await harness.runtime.setSnapshot(rawSnapshot("7"));
    const directPointer = {
      x: 0.25,
      y: 0.75,
      directInteraction: true,
    } as const;
    expect(harness.runtime.setPointer(directPointer)).toBe(true);
    expect(harness.director.pointers.at(-1)).toEqual(directPointer);
    const recoveryCallsStart = harness.director.pointers.length;

    harness.view.canvas.dispatchEvent(
      new Event("webglcontextlost", { cancelable: true }),
    );
    harness.view.canvas.dispatchEvent(new Event("webglcontextrestored"));
    await expect(harness.runtime.setSnapshot(rawSnapshot("7"))).resolves.toBe(true);

    const recoveryPointers = harness.director.pointers.slice(recoveryCallsStart);
    expect(recoveryPointers.length).toBeGreaterThan(0);
    expect(recoveryPointers.every((pointer) => pointer === null)).toBe(true);
  });

  it("never replays pointer observations cleared by suspension", async () => {
    for (const source of ["hidden", "paused", "policy"] as const) {
      const harness = createHarness();
      await harness.runtime.setSnapshot(rawSnapshot("1"));
      expect(harness.runtime.setPointer({
        x: 0.25,
        y: 0.75,
        directInteraction: true,
      })).toBe(true);
      const callsBeforeSuspension = harness.director.pointers.length;

      if (source === "hidden") {
        harness.page.hidden = true;
        harness.page.dispatchEvent(new Event("visibilitychange"));
      } else if (source === "paused") {
        harness.runtime.setPaused(true);
      } else {
        await harness.runtime.setSnapshot(rawSnapshot("2", {
          renderPolicy: "suspended",
        }));
      }
      expect(harness.runtime.setPointer({
        x: 0.8,
        y: 0.2,
        directInteraction: false,
      })).toBe(true);

      if (source === "hidden") {
        harness.page.hidden = false;
        harness.page.dispatchEvent(new Event("visibilitychange"));
        await harness.runtime.setSnapshot(rawSnapshot("2"));
      } else if (source === "paused") {
        harness.runtime.setPaused(false);
        await harness.runtime.setSnapshot(rawSnapshot("2"));
      } else {
        await harness.runtime.setSnapshot(rawSnapshot("3"));
      }

      const afterSuspension = harness.director.pointers.slice(
        callsBeforeSuspension,
      );
      expect(afterSuspension.length).toBeGreaterThan(0);
      expect(afterSuspension.every((pointer) => pointer === null)).toBe(true);
    }
  });

  it("discards pointer observations from explicit stops before hydration", async () => {
    const hidden = createHarness({ pageInitiallyHidden: true });
    expect(hidden.runtime.setPointer({
      x: 0.2,
      y: 0.8,
      directInteraction: true,
    })).toBe(true);
    hidden.page.hidden = false;
    hidden.page.dispatchEvent(new Event("visibilitychange"));
    await hidden.runtime.setSnapshot(rawSnapshot("1"));
    expect(hidden.director.pointers.every((pointer) => pointer === null)).toBe(true);

    const loading = createHarness({ deferInitialization: true });
    const suspended = loading.runtime.setSnapshot(rawSnapshot("1", {
      renderPolicy: "suspended",
    }));
    expect(loading.runtime.setPointer({
      x: 0.8,
      y: 0.2,
      directInteraction: false,
    })).toBe(true);
    loading.resolveInitialization();
    await suspended;
    await loading.runtime.setSnapshot(rawSnapshot("2"));
    expect(loading.director.pointers.every((pointer) => pointer === null)).toBe(true);
  });

  it("acknowledges one same-sequence event retry after recovery without redispatch", async () => {
    const harness = createHarness();
    await harness.runtime.setSnapshot(rawSnapshot("7"));
    expect(harness.runtime.dispatchEvent(rawEvent("9", "requestArrived"))).toBe(true);
    expect(harness.director.events.map(({ sequence }) => sequence)).toEqual([9n]);

    harness.view.canvas.dispatchEvent(
      new Event("webglcontextlost", { cancelable: true }),
    );
    harness.view.canvas.dispatchEvent(new Event("webglcontextrestored"));
    await expect(harness.runtime.setSnapshot(rawSnapshot("7"))).resolves.toBe(true);

    expect(harness.runtime.dispatchEvent(rawEvent("9", "requestArrived", {
      contextEpoch: "1",
    }))).toBe(false);
    expect(harness.runtime.dispatchEvent(rawEvent("9", "requestArrived"))).toBe(true);
    expect(harness.director.events.map(({ sequence }) => sequence)).toEqual([9n]);
    expect(harness.runtime.dispatchEvent(rawEvent("9", "requestArrived"))).toBe(false);
  });

  it("clears recovery retry allowance when a newer event arrives", async () => {
    const harness = createHarness();
    await harness.runtime.setSnapshot(rawSnapshot("7"));
    expect(harness.runtime.dispatchEvent(rawEvent("9", "requestArrived"))).toBe(true);
    harness.view.canvas.dispatchEvent(
      new Event("webglcontextlost", { cancelable: true }),
    );
    harness.view.canvas.dispatchEvent(new Event("webglcontextrestored"));
    await expect(harness.runtime.setSnapshot(rawSnapshot("7"))).resolves.toBe(true);

    expect(harness.runtime.dispatchEvent(rawEvent("10", "turnFailed"))).toBe(true);
    expect(harness.runtime.dispatchEvent(rawEvent("9", "requestArrived"))).toBe(false);
    expect(harness.director.events.map(({ sequence }) => sequence)).toEqual([9n, 10n]);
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

  it("fences an active one-shot before avatar playback mutation and ignores stale callbacks", async () => {
    const clock = { now: 0, nowMilliseconds: () => clock.now };
    const maleSwitch = deferred<void>();
    const controlled = createControlledPlayback(async (avatar) => {
      if (avatar === "male") {
        await maleSwitch.promise;
      }
    });
    const reactions: Array<{
      reaction: BehaviorReaction;
      lifecycle: (phase: "started" | "finished" | "cancelled") => void;
    }> = [];
    const completed: bigint[] = [];
    const cancelReaction = vi.fn();
    const sink: BehaviorSink = {
      applyPersistent: vi.fn(),
      applyProcedural: vi.fn(),
      cancelReaction,
      playReaction: (reaction, _generation, lifecycle) => {
        reactions.push({ reaction, lifecycle });
      },
    };
    const director = new BehaviorDirector(
      sink,
      (sequence) => completed.push(sequence),
      undefined,
      clock,
    );
    const harness = createHarness({
      frameClock: clock,
      runtimeDirector: director,
      runtimePlayback: controlled.playback,
    });
    await harness.runtime.setSnapshot(rawSnapshot("1", {
      avatar: "female",
      mode: "needsInput",
    }));
    expect(harness.runtime.dispatchEvent(rawEvent("1", "requestArrived"))).toBe(true);
    clock.now = 160;
    director.tick(0.16, { blinkWeight: 0, vowelWeight: 0 });
    reactions[0]?.lifecycle("started");

    const replacement = harness.runtime.setSnapshot(rawSnapshot("2", {
      avatar: "male",
      mode: "needsInput",
    }));
    expect(cancelReaction).toHaveBeenCalledOnce();
    reactions[0]?.lifecycle("finished");
    clock.now += 2_000;
    director.tick(2, { blinkWeight: 0, vowelWeight: 0 });
    expect(completed).toEqual([]);
    maleSwitch.resolve();
    await replacement;

    await harness.runtime.setSnapshot(rawSnapshot("3", {
      avatar: "male",
      mode: "error",
    }));
    expect(harness.runtime.dispatchEvent(rawEvent("2", "turnFailed"))).toBe(true);
    clock.now += 160;
    director.tick(0.16, { blinkWeight: 0, vowelWeight: 0 });
    expect(reactions.map(({ reaction }) => reaction.motion)).toEqual([
      "hand_raising",
      "thoughtful_head_shake",
    ]);
    reactions[1]?.lifecycle("started");
    reactions[1]?.lifecycle("finished");
    clock.now += 800;
    director.tick(0.8, { blinkWeight: 0, vowelWeight: 0 });
    expect(completed).toEqual([2n]);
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
    expect(harness.ambient.reset).toHaveBeenCalledTimes(2);
  });

  it("starts continuity suspended when the page is initially hidden", async () => {
    const harness = createHarness({ pageInitiallyHidden: true });
    expect(harness.director.suspend).toHaveBeenCalledOnce();
    await harness.runtime.setSnapshot(rawSnapshot("1"));
    expect(harness.director.resume).not.toHaveBeenCalled();

    harness.page.hidden = false;
    harness.page.dispatchEvent(new Event("visibilitychange"));
    expect(harness.director.resume).toHaveBeenCalledOnce();
  });

  it("suspends and resumes continuity for every adaptive-loop stop source", async () => {
    const harness = createHarness();
    await harness.runtime.setSnapshot(rawSnapshot("1"));
    expect(harness.director.resume).toHaveBeenCalledTimes(1);

    harness.page.hidden = true;
    harness.page.dispatchEvent(new Event("visibilitychange"));
    expect(harness.director.suspend).toHaveBeenCalledTimes(1);
    harness.page.hidden = false;
    harness.page.dispatchEvent(new Event("visibilitychange"));
    expect(harness.director.resume).toHaveBeenCalledTimes(2);

    harness.runtime.setPaused(true);
    expect(harness.director.suspend).toHaveBeenCalledTimes(2);
    harness.runtime.setPaused(false);
    expect(harness.director.resume).toHaveBeenCalledTimes(3);

    await harness.runtime.setSnapshot(rawSnapshot("2", {
      renderPolicy: "suspended",
    }));
    expect(harness.director.suspend).toHaveBeenCalledTimes(3);
    await harness.runtime.setSnapshot(rawSnapshot("3"));
    expect(harness.director.resume).toHaveBeenCalledTimes(4);

    harness.view.canvas.dispatchEvent(new Event("webglcontextlost", {
      cancelable: true,
    }));
    expect(harness.director.suspend).toHaveBeenCalledTimes(4);
    harness.view.canvas.dispatchEvent(new Event("webglcontextrestored"));
    expect(harness.director.resume).toHaveBeenCalledTimes(4);
    await harness.runtime.setSnapshot(rawSnapshot("3"));
    expect(harness.director.resume).toHaveBeenCalledTimes(5);
  });

  it("resumes continuity only after overlapping stop sources all clear", async () => {
    const harness = createHarness();
    await harness.runtime.setSnapshot(rawSnapshot("1"));
    const resumes = harness.director.resume.mock.calls.length;

    harness.page.hidden = true;
    harness.page.dispatchEvent(new Event("visibilitychange"));
    harness.runtime.setPaused(true);
    harness.view.canvas.dispatchEvent(new Event("webglcontextlost", {
      cancelable: true,
    }));

    harness.page.hidden = false;
    harness.page.dispatchEvent(new Event("visibilitychange"));
    harness.runtime.setPaused(false);
    expect(harness.director.resume).toHaveBeenCalledTimes(resumes);

    harness.view.canvas.dispatchEvent(new Event("webglcontextrestored"));
    expect(harness.director.resume).toHaveBeenCalledTimes(resumes);
    await harness.runtime.setSnapshot(rawSnapshot("1"));
    expect(harness.director.resume).toHaveBeenCalledTimes(resumes + 1);
  });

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

    director.activeReaction = true;
    harness.runtime.noteAnimationTransition();
    expect(harness.runtime.framesPerSecond).toBe(60);
    clock.now = 2_000;
    expect(harness.runtime.framesPerSecond).toBe(30);

    director.activeReaction = false;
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
  pageInitiallyHidden?: boolean;
  wallClock?: { nowMilliseconds(): bigint };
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
  page.hidden = options.pageInitiallyHidden ?? false;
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
    setReducedMotion: vi.fn(),
    switchAvatar: vi.fn(async () => "applied" as const),
    update: vi.fn(),
  } satisfies RuntimePlayback;
  const runtime = new ProductionCharacterRuntime({
    ambient,
    director: options.runtimeDirector ?? director,
    frameClock: options.frameClock,
    wallClock: options.wallClock ?? { nowMilliseconds: () => 1_000n },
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
    setReducedMotion: vi.fn(),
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
    setReducedMotion: vi.fn(),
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
  public eventExpiries: number[] = [];
  public pointers: Array<NormalizedPointer | null> = [];
  public dispose = vi.fn();
  public resume = vi.fn();
  public suspend = vi.fn();
  public activeReaction = false;
  public acceptEvents = true;

  public get hasActiveReaction(): boolean {
    return this.activeReaction;
  }

  public prepareSnapshot(_snapshot: CharacterSnapshot): void {}

  public setSnapshot(snapshot: CharacterSnapshot): boolean {
    this.snapshots.push(snapshot);
    return this.acceptEvents;
  }

  public replaySnapshot(snapshot: CharacterSnapshot): boolean {
    this.replays.push(snapshot);
    return true;
  }

  public dispatchEvent(event: CharacterEvent, expiresAtMilliseconds: number): boolean {
    this.events.push(event);
    this.eventExpiries.push(expiresAtMilliseconds);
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
  public reset = vi.fn();
  public tick = vi.fn((): AmbientFrame => ({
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
    contextEpoch: "0",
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

function rawEvent(
  sequence: string,
  kind: string,
  overrides: Record<string, unknown> = {},
): Record<string, unknown> {
  return {
    protocolVersion: 3,
    sequence,
    contextEpoch: "0",
    occurredAtMilliseconds: "1000",
    importance: "normal",
    kind,
    ...overrides,
  };
}
