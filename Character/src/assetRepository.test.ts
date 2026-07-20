import { Group } from "three";
import type { VRM } from "@pixiv/three-vrm";
import { VRMAnimation } from "@pixiv/three-vrm-animation";
import { describe, expect, it, vi } from "vitest";

import { MOTIONS, PRODUCTION_MOTIONS } from "./catalog";
import {
  AssetRepository,
  BUNDLED_ASSET_BASE_URL,
  runtimeAssetBaseUrl,
  type LoadedAsset,
} from "./assetRepository";

function fakeVrm(): VRM {
  return {
    scene: new Group(),
    update: vi.fn(),
  } as unknown as VRM;
}

describe("AssetRepository", () => {
  it("uses the restricted asset scheme only for packaged file pages", () => {
    expect(BUNDLED_ASSET_BASE_URL).toBe("desktop-pet-asset://runtime/");
    expect(runtimeAssetBaseUrl("file:", "./")).toBe(
      "desktop-pet-asset://runtime/",
    );
    expect(runtimeAssetBaseUrl("http:", "./")).toBe("./");
    expect(runtimeAssetBaseUrl("https:", "/character/")).toBe(
      "/character/",
    );
  });

  it("loads each motion once and reuses one shared result", async () => {
    const loadAsync = vi.fn(async (_url: string): Promise<LoadedAsset> => ({
      userData: { vrmAnimations: [new VRMAnimation()] },
    }));
    const repository = new AssetRepository(
      { loadAsync },
      "/base/",
      PRODUCTION_MOTIONS,
    );

    const first = repository.loadMotions();
    const concurrent = repository.loadMotions();

    expect(concurrent).toBe(first);

    const motions = await first;
    const reused = await repository.loadMotions();

    expect(reused).toBe(motions);
    expect([...motions.keys()]).toEqual(MOTIONS.map(({ id }) => id));
    expect(loadAsync.mock.calls.map(([url]) => url)).toEqual(
      MOTIONS.map(({ path }) => `/base/${path}`),
    );
  });

  it("clears a failed motion request so initialization can retry", async () => {
    let attempt = 0;
    const loadAsync = vi.fn(async (url: string): Promise<LoadedAsset> => {
      if (url.endsWith("Breathing Idle.vrma") && attempt++ === 0) {
        throw new Error("offline");
      }

      return { userData: { vrmAnimations: [new VRMAnimation()] } };
    });
    const repository = new AssetRepository({ loadAsync }, "/", PRODUCTION_MOTIONS);

    await expect(repository.loadMotions()).rejects.toThrow(
      "Unable to load motions-v2/Breathing Idle.vrma: offline",
    );
    const retried = await repository.loadMotions();

    expect(retried.size).toBe(7);
    expect(loadAsync).toHaveBeenCalledTimes(14);
  });

  it("rejects malformed motion files", async () => {
    const loadAsync = vi.fn(async (): Promise<LoadedAsset> => ({
      userData: { vrmAnimations: [] },
    }));
    const repository = new AssetRepository({ loadAsync }, "/", PRODUCTION_MOTIONS);

    await expect(repository.loadMotions()).rejects.toThrow(
      "motions-v2/Breathing Idle.vrma did not contain exactly one VRM animation",
    );
  });

  it("rejects expression or look-at ownership in an injected motion", async () => {
    const contaminated = new VRMAnimation();
    contaminated.lookAtTrack = {} as never;
    const loadAsync = vi.fn(async (): Promise<LoadedAsset> => ({
      userData: { vrmAnimations: [contaminated] },
    }));
    const repository = new AssetRepository(
      { loadAsync },
      "/",
      PRODUCTION_MOTIONS.slice(0, 1),
    );

    await expect(repository.loadMotions()).rejects.toThrow(
      "must contain humanoid tracks only",
    );
  });

  it("loads and validates the selected avatar", async () => {
    const vrm = fakeVrm();
    const loadAsync = vi.fn(async (): Promise<LoadedAsset> => ({
      userData: { vrm },
    }));
    const repository = new AssetRepository(
      { loadAsync },
      "/character/",
      PRODUCTION_MOTIONS,
    );

    await expect(repository.loadAvatar("male")).resolves.toBe(vrm);
    expect(loadAsync).toHaveBeenCalledWith("/character/models/male.vrm");
  });

  it("rejects an avatar without a usable VRM scene", async () => {
    const loadAsync = vi.fn(async (): Promise<LoadedAsset> => ({
      userData: { vrm: {} },
    }));
    const repository = new AssetRepository({ loadAsync }, "/", PRODUCTION_MOTIONS);

    await expect(repository.loadAvatar("female")).rejects.toThrow(
      "models/female.vrm did not contain a valid VRM",
    );
  });
});
