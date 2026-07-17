import { Group } from "three";
import type { VRM } from "@pixiv/three-vrm";
import { VRMAnimation } from "@pixiv/three-vrm-animation";
import { describe, expect, it, vi } from "vitest";

import { MOTIONS } from "./catalog";
import {
  AssetRepository,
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
  it("uses the native root-confined asset scheme only for bundled file pages", () => {
    expect(runtimeAssetBaseUrl("file:", "./")).toBe(
      "desktop-pet-asset://runtime/",
    );
    expect(runtimeAssetBaseUrl("https:", "./")).toBe("./");
    expect(runtimeAssetBaseUrl("http:", "/character/")).toBe("/character/");
  });

  it("loads each motion once and reuses one shared result", async () => {
    const loadAsync = vi.fn(async (_url: string): Promise<LoadedAsset> => ({
      userData: { vrmAnimations: [new VRMAnimation()] },
    }));
    const repository = new AssetRepository({ loadAsync }, "/base/");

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

  it("retries only a failed motion while preserving successful cache entries", async () => {
    let attempt = 0;
    const loadAsync = vi.fn(async (url: string): Promise<LoadedAsset> => {
      if (url.endsWith("standing_idle.vrma") && attempt++ === 0) {
        throw new Error("offline");
      }

      return { userData: { vrmAnimations: [new VRMAnimation()] } };
    });
    const repository = new AssetRepository({ loadAsync }, "/");

    await expect(repository.loadMotions()).rejects.toThrow(
      "Unable to load motions/standing_idle.vrma: offline",
    );
    const retried = await repository.loadMotions();

    expect(retried.size).toBe(6);
    expect(loadAsync).toHaveBeenCalledTimes(7);
    expect(
      loadAsync.mock.calls.filter(([url]) =>
        url.endsWith("standing_idle.vrma"),
      ),
    ).toHaveLength(2);
    for (const { path } of MOTIONS.slice(1)) {
      expect(
        loadAsync.mock.calls.filter(([url]) => url.endsWith(path)),
      ).toHaveLength(1);
    }
  });

  it("rejects malformed motion files", async () => {
    const loadAsync = vi.fn(async (): Promise<LoadedAsset> => ({
      userData: { vrmAnimations: [] },
    }));
    const repository = new AssetRepository({ loadAsync }, "/");

    await expect(repository.loadMotions()).rejects.toThrow(
      "motions/standing_idle.vrma did not contain exactly one VRM animation",
    );
  });

  it("loads and validates the selected avatar", async () => {
    const vrm = fakeVrm();
    const loadAsync = vi.fn(async (): Promise<LoadedAsset> => ({
      userData: { vrm },
    }));
    const repository = new AssetRepository({ loadAsync }, "/character/");

    await expect(repository.loadAvatar("male")).resolves.toBe(vrm);
    expect(loadAsync).toHaveBeenCalledWith("/character/models/male.vrm");
  });

  it("rejects an avatar without a usable VRM scene", async () => {
    const loadAsync = vi.fn(async (): Promise<LoadedAsset> => ({
      userData: { vrm: {} },
    }));
    const repository = new AssetRepository({ loadAsync }, "/");

    await expect(repository.loadAvatar("female")).rejects.toThrow(
      "models/female.vrm did not contain a valid VRM",
    );
  });
});
