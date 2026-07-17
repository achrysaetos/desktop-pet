import type {
  AttentionMode,
  AvatarId,
  Mood,
  Reaction,
} from "./runtimeProtocol";
import { describe, expect, it, vi } from "vitest";

import {
  CharacterRuntime,
  installCharacterFacade,
} from "./characterRuntime";
import { RendererCallbacks } from "./rendererCallbacks";

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((resolvePromise, rejectPromise) => {
    resolve = resolvePromise;
    reject = rejectPromise;
  });
  return { promise, reject, resolve };
}

function createHarness(
  hooks: {
    onDispose?: () => void;
    reportError?: (
      code: string,
      message: string,
      recoverable: boolean,
    ) => void;
  } = {},
) {
  const snapshot: { avatar: AvatarId | null } = { avatar: null };
  const animations = {
    get snapshot() {
      return snapshot;
    },
    initialize: vi.fn(async (avatar: AvatarId) => {
      snapshot.avatar = avatar;
      return "applied" as const;
    }),
    switchAvatar: vi.fn(async (avatar: AvatarId) => {
      snapshot.avatar = avatar;
      return "applied" as const;
    }),
    requestMotion: vi.fn(),
    replaceMotion: vi.fn(),
    dispose: vi.fn(),
  };
  const renderer = {
    setMaximumPixelRatio: vi.fn(),
    setReduceMotion: vi.fn(),
    setVisible: vi.fn(),
    noteInteraction: vi.fn(),
    dispose: vi.fn(),
  };
  const life = {
    configure: vi.fn(),
    setIntent: vi.fn(
      (
        _mood: Mood,
        _speaking: boolean,
        _attention: AttentionMode,
      ) => undefined,
    ),
    setAttentionTarget: vi.fn(),
  };
  const runtime = new CharacterRuntime({
    animations,
    renderer,
    life,
    ...hooks,
  });
  return { animations, life, renderer, runtime, snapshot };
}

describe("CharacterRuntime", () => {
  it("awaits a usable avatar before configure completes", async () => {
    const harness = createHarness();
    const loading = deferred<"applied">();
    harness.animations.initialize.mockReturnValueOnce(loading.promise);
    let settled = false;

    const operation = harness.runtime
      .receive("configure", {
        protocolVersion: 1,
        avatar: "male",
        reduceMotion: true,
        maximumPixelRatio: 0.75,
      })
      .then(() => {
        settled = true;
      });
    await Promise.resolve();

    expect(settled).toBe(false);
    expect(harness.renderer.setMaximumPixelRatio).toHaveBeenCalledWith(0.75);
    expect(harness.renderer.setReduceMotion).toHaveBeenCalledWith(true);
    expect(harness.life.configure).toHaveBeenCalledWith(true);

    loading.resolve("applied");
    await operation;
    expect(settled).toBe(true);
  });

  it("reports bounded categorized avatar failures and preserves the active avatar", async () => {
    const postMessage = vi.fn();
    const callbacks = new RendererCallbacks({ postMessage }, false);
    const harness = createHarness({
      reportError: (code, message, recoverable) =>
        callbacks.error(code, message, recoverable),
    });
    harness.snapshot.avatar = "female";
    harness.animations.switchAvatar.mockRejectedValueOnce(
      new Error(`avatar unusable ${"😀".repeat(600)}`),
    );

    await expect(
      harness.runtime.receive("configure", {
        protocolVersion: 1,
        avatar: "male",
        reduceMotion: false,
        maximumPixelRatio: 1.5,
      }),
    ).rejects.toThrow("avatar unusable");

    expect(harness.snapshot.avatar).toBe("female");
    expect(postMessage).toHaveBeenCalledOnce();
    const callback = postMessage.mock.calls[0]?.[0] as {
      code: string;
      message: string;
      recoverable: boolean;
    };
    expect(callback.code).toBe("avatar_configuration_failed");
    expect([...callback.message]).toHaveLength(512);
    expect(callback.recoverable).toBe(true);
    expect(harness.animations.dispose).not.toHaveBeenCalled();
    expect(harness.renderer.dispose).not.toHaveBeenCalled();
  });

  it("routes intent, replacement reactions, attention, and visibility", async () => {
    const harness = createHarness();
    await harness.runtime.receive("setIntent", {
      protocolVersion: 1,
      base: "speaking",
      mood: "focused",
      speaking: true,
      attention: "speechBubble",
    });
    await harness.runtime.receive("react", reaction("greeting", 1));
    await harness.runtime.receive("react", reaction("rejection", 2));
    await harness.runtime.receive("setAttentionTarget", {
      protocolVersion: 1,
      x: 0.5,
      y: -0.25,
      active: true,
    });
    await harness.runtime.receive("setVisibility", {
      protocolVersion: 1,
      visible: false,
    });

    expect(harness.life.setIntent).toHaveBeenCalledWith(
      "focused",
      true,
      "speechBubble",
    );
    expect(harness.animations.requestMotion).toHaveBeenNthCalledWith(
      1,
      "talking",
    );
    expect(harness.animations.requestMotion).toHaveBeenNthCalledWith(
      2,
      "thoughtful_head_nod",
    );
    expect(harness.animations.replaceMotion).toHaveBeenCalledWith(
      "thoughtful_head_shake",
    );
    expect(harness.life.setAttentionTarget).toHaveBeenCalledWith(
      0.5,
      -0.25,
      true,
    );
    expect(harness.renderer.setVisible).toHaveBeenCalledWith(false);
  });

  it("interrupts reactions for actionable intent and substitutes dances", async () => {
    const harness = createHarness();
    await harness.runtime.receive(
      "react",
      reaction("playfulDanceArms", 1),
    );
    await harness.runtime.receive("setIntent", {
      protocolVersion: 1,
      base: "waitingForApproval",
      mood: "surprised",
      speaking: false,
      attention: "controlsPanel",
    });
    await harness.runtime.receive("configure", {
      protocolVersion: 1,
      avatar: "female",
      reduceMotion: true,
      maximumPixelRatio: 1,
    });
    await harness.runtime.receive(
      "react",
      reaction("playfulDanceSnake", 2),
    );

    expect(harness.animations.replaceMotion).toHaveBeenNthCalledWith(
      1,
      "standing_idle",
    );
    expect(harness.animations.requestMotion).toHaveBeenLastCalledWith(
      "thoughtful_head_nod",
    );
  });

  it("resumes the latest persistent motion when a reaction completes", async () => {
    const harness = createHarness();
    await harness.runtime.receive("react", reaction("greeting", 1));
    await harness.runtime.receive("setIntent", {
      protocolVersion: 1,
      base: "speaking",
      mood: "focused",
      speaking: true,
      attention: "speechBubble",
    });

    harness.runtime.completeActiveReaction();

    expect(harness.animations.requestMotion).toHaveBeenLastCalledWith(
      "talking",
    );
  });

  it("coalesces suspended state and applies the correct reaction policy", async () => {
    const harness = createHarness();
    harness.runtime.suspend("discard");

    const discardedReaction = harness.runtime.receive(
      "react",
      reaction("greeting", 1),
    );
    const supersededConfiguration = harness.runtime.receive("configure", {
      protocolVersion: 1,
      avatar: "male",
      reduceMotion: false,
      maximumPixelRatio: 1,
    });
    const configuration = harness.runtime.receive("configure", {
      protocolVersion: 1,
      avatar: "female",
      reduceMotion: true,
      maximumPixelRatio: 0.75,
    });
    const oldIntent = harness.runtime.receive("setIntent", {
      protocolVersion: 1,
      base: "working",
      mood: "focused",
      speaking: false,
      attention: "controlsPanel",
    });
    const intent = harness.runtime.receive("setIntent", {
      protocolVersion: 1,
      base: "speaking",
      mood: "curious",
      speaking: true,
      attention: "speechBubble",
    });
    const oldAttention = harness.runtime.receive("setAttentionTarget", {
      protocolVersion: 1,
      x: -1,
      y: 1,
      active: true,
    });
    const attention = harness.runtime.receive("setAttentionTarget", {
      protocolVersion: 1,
      x: 0.5,
      y: -0.25,
      active: true,
    });
    const oldVisibility = harness.runtime.receive("setVisibility", {
      protocolVersion: 1,
      visible: true,
    });
    const visibility = harness.runtime.receive("setVisibility", {
      protocolVersion: 1,
      visible: false,
    });

    await expect(discardedReaction).resolves.toMatchObject({
      applied: false,
      discarded: true,
    });
    await expect(supersededConfiguration).resolves.toMatchObject({
      coalesced: true,
    });
    await expect(oldIntent).resolves.toMatchObject({ coalesced: true });
    await expect(oldAttention).resolves.toMatchObject({ coalesced: true });
    await expect(oldVisibility).resolves.toMatchObject({ coalesced: true });
    expect(harness.animations.initialize).not.toHaveBeenCalled();

    const initialResume = harness.runtime.resume();
    await Promise.all([configuration, intent, attention, visibility]);
    await expect(initialResume).resolves.toBe(true);
    expect(harness.animations.initialize).toHaveBeenCalledOnce();
    expect(harness.animations.initialize).toHaveBeenCalledWith("female");
    expect(harness.life.setIntent).toHaveBeenLastCalledWith(
      "curious",
      true,
      "speechBubble",
    );
    expect(harness.life.setAttentionTarget).toHaveBeenCalledOnce();
    expect(harness.life.setAttentionTarget).toHaveBeenCalledWith(
      0.5,
      -0.25,
      true,
    );
    expect(harness.renderer.setVisible).toHaveBeenCalledOnce();
    expect(harness.renderer.setVisible).toHaveBeenCalledWith(false);
    expect(harness.animations.requestMotion).not.toHaveBeenCalledWith(
      "thoughtful_head_nod",
    );

    harness.runtime.suspend("newest");
    const oldReaction = harness.runtime.receive(
      "react",
      reaction("acknowledge", 2),
    );
    const newestReaction = harness.runtime.receive(
      "react",
      reaction("rejection", 3),
    );
    await expect(oldReaction).resolves.toMatchObject({ coalesced: true });
    const restored = harness.runtime.resume();
    await newestReaction;
    await expect(restored).resolves.toBe(true);
    expect(harness.animations.requestMotion).toHaveBeenLastCalledWith(
      "thoughtful_head_shake",
    );
  });

  it("serializes replay generations across repeated context restoration", async () => {
    const harness = createHarness();
    const loading = deferred<"applied">();
    harness.animations.initialize.mockReturnValueOnce(loading.promise);
    harness.runtime.suspend("newest");
    const configuration = harness.runtime.receive("configure", {
      protocolVersion: 1,
      avatar: "female",
      reduceMotion: false,
      maximumPixelRatio: 1,
    });
    const firstRestore = harness.runtime.resume();
    await Promise.resolve();

    harness.runtime.suspend("newest");
    const intent = harness.runtime.receive("setIntent", {
      protocolVersion: 1,
      base: "working",
      mood: "focused",
      speaking: false,
      attention: "controlsPanel",
    });
    let secondSettled = false;
    const secondRestore = harness.runtime.resume().then((value) => {
      secondSettled = true;
      return value;
    });
    await Promise.resolve();

    expect(secondSettled).toBe(false);
    expect(harness.life.setIntent).not.toHaveBeenCalled();

    loading.resolve("applied");
    await configuration;
    await intent;
    await expect(firstRestore).resolves.toBe(false);
    await expect(secondRestore).resolves.toBe(true);
    expect(harness.life.setIntent).toHaveBeenCalledOnce();
  });

  it("attempts every cleanup once and remains terminal after cleanup throws", async () => {
    const onDispose = vi.fn();
    const harness = createHarness({ onDispose });
    harness.animations.dispose.mockImplementationOnce(() => {
      throw new Error("animation cleanup failed");
    });
    harness.renderer.dispose.mockImplementationOnce(() => {
      throw new Error("renderer cleanup failed");
    });

    await expect(
      harness.runtime.receive("dispose", { protocolVersion: 1 }),
    ).rejects.toThrow("animation cleanup failed");
    expect(harness.animations.dispose).toHaveBeenCalledOnce();
    expect(harness.renderer.dispose).toHaveBeenCalledOnce();
    expect(onDispose).toHaveBeenCalledOnce();

    await expect(
      harness.runtime.receive("dispose", { protocolVersion: 1 }),
    ).resolves.toEqual({ disposed: true });
    expect(harness.animations.dispose).toHaveBeenCalledOnce();
    expect(harness.renderer.dispose).toHaveBeenCalledOnce();
    expect(onDispose).toHaveBeenCalledOnce();
  });

  it("does not report late avatar failures after terminal disposal", async () => {
    const reportError = vi.fn();
    const harness = createHarness({ reportError });
    const loading = deferred<"applied">();
    harness.animations.initialize.mockReturnValueOnce(loading.promise);
    const configuration = harness.runtime.receive("configure", {
      protocolVersion: 1,
      avatar: "female",
      reduceMotion: false,
      maximumPixelRatio: 1,
    });
    await Promise.resolve();

    await harness.runtime.receive("dispose", { protocolVersion: 1 });
    loading.reject(new Error("late avatar failure"));

    await expect(configuration).rejects.toThrow(/disposed/);
    expect(reportError).not.toHaveBeenCalled();
  });

  it("installs one constant facade and makes disposal terminal", async () => {
    const harness = createHarness();
    const target: Record<string, unknown> = {};
    const facade = installCharacterFacade(harness.runtime, target);

    expect(target.desktopPetCharacter).toBe(facade);
    await expect(
      facade.receive("dispose", { protocolVersion: 1 }),
    ).resolves.toEqual({ disposed: true });
    await expect(
      facade.receive("dispose", { protocolVersion: 1 }),
    ).resolves.toEqual({ disposed: true });
    await expect(
      facade.receive("setVisibility", {
        protocolVersion: 1,
        visible: true,
      }),
    ).rejects.toThrow(/disposed/);
    expect(harness.animations.dispose).toHaveBeenCalledOnce();
    expect(harness.renderer.dispose).toHaveBeenCalledOnce();
    expect(() => installCharacterFacade(harness.runtime, target)).toThrow(
      /already installed/,
    );
  });
});

function reaction(reaction: Reaction, sequence: number) {
  return { protocolVersion: 1 as const, reaction, sequence };
}
