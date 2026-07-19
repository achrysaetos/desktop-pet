import { Group } from "three";
import type { VRM } from "@pixiv/three-vrm";
import { VRMAnimation } from "@pixiv/three-vrm-animation";
import { describe, expect, it, vi } from "vitest";

import { motionId } from "./motionManifest";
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

  it("coalesces one motion request and caches success", async () => {
    const animation = new VRMAnimation();
    const loadAsync = vi.fn(async (): Promise<LoadedAsset> => ({
      userData: { vrmAnimations: [animation] },
    }));
    const repository = new AssetRepository({ loadAsync }, "/base/");

    const first = repository.loadMotion(motionId("v2_thinking"));
    const concurrent = repository.loadMotion(motionId("v2_thinking"));

    expect(concurrent).toBe(first);
    await expect(first).resolves.toBe(animation);
    expect(loadAsync).toHaveBeenCalledOnce();
    expect(repository.motionStatus(motionId("v2_thinking"))).toBe("loaded");
  });

  it("marks one lazy failure unavailable without poisoning another motion", async () => {
    const animation = new VRMAnimation();
    const loadAsync = vi.fn(async (url: string): Promise<LoadedAsset> => {
      if (url.endsWith("Dance A.vrma")) {
        throw new Error("offline");
      }

      return { userData: { vrmAnimations: [animation] } };
    });
    const repository = new AssetRepository({ loadAsync }, "/");

    await expect(repository.loadMotion(motionId("dance_a"))).resolves.toBeNull();
    await expect(repository.loadMotion(motionId("standing_idle"))).resolves.toBe(animation);
    expect(repository.motionStatus(motionId("dance_a"))).toBe("unavailable");
    expect(repository.motionStatus(motionId("standing_idle"))).toBe("loaded");
  });

  it("rejects bootstrap when a required motion fails", async () => {
    const loadAsync = vi.fn(async (url: string): Promise<LoadedAsset> => {
      if (url.endsWith("standing_idle.vrma")) {
        throw new Error("offline");
      }

      return { userData: { vrmAnimations: [new VRMAnimation()] } };
    });
    const repository = new AssetRepository({ loadAsync }, "/");

    await expect(repository.loadBootstrap()).rejects.toThrow("bootstrap motion");
  });

  it("reports loading before a motion resolves", async () => {
    let resolveLoad: ((asset: LoadedAsset) => void) | undefined;
    const loadAsync = vi.fn(
      () => new Promise<LoadedAsset>((resolve) => { resolveLoad = resolve; }),
    );
    const repository = new AssetRepository({ loadAsync }, "/");

    expect(repository.motionStatus(motionId("v2_thinking"))).toBe("unrequested");
    const request = repository.loadMotion(motionId("v2_thinking"));
    expect(repository.motionStatus(motionId("v2_thinking"))).toBe("loading");
    resolveLoad?.({ userData: { vrmAnimations: [new VRMAnimation()] } });
    await request;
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
