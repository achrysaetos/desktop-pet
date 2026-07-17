import type { AvatarId, Mood, Reaction } from "./runtimeProtocol";
import { describe, expect, it, vi } from "vitest";

import {
  CharacterRuntime,
  installCharacterFacade,
} from "./characterRuntime";

function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((resolvePromise, rejectPromise) => {
    resolve = resolvePromise;
    reject = rejectPromise;
  });
  return { promise, reject, resolve };
}

function createHarness() {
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
    setIntent: vi.fn((_mood: Mood, _speaking: boolean) => undefined),
    setAttentionTarget: vi.fn(),
  };
  const runtime = new CharacterRuntime({ animations, renderer, life });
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

  it("reports avatar configuration failures through the awaited result", async () => {
    const harness = createHarness();
    harness.animations.initialize.mockRejectedValueOnce(
      new Error("avatar unusable"),
    );

    await expect(
      harness.runtime.receive("configure", {
        protocolVersion: 1,
        avatar: "female",
        reduceMotion: false,
        maximumPixelRatio: 1.5,
      }),
    ).rejects.toThrow("avatar unusable");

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

    expect(harness.life.setIntent).toHaveBeenCalledWith("focused", true);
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
