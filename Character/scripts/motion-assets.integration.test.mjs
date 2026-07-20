import { readFile } from "node:fs/promises";

import { VRMLoaderPlugin } from "@pixiv/three-vrm";
import { VRMAnimationLoaderPlugin } from "@pixiv/three-vrm-animation";
import { GLTFLoader } from "three/addons/loaders/GLTFLoader.js";
import { describe, expect, it } from "vitest";

import { PRODUCTION_MOTIONS } from "../src/productionMotionCatalog.generated";
import { THREE_VRM_PLAYBACK } from "../src/threeVrmPlayback";

globalThis.self = globalThis;

describe("canonical production motion construction", () => {
  it("constructs every seven-primary humanoid clip on both production avatars", async () => {
    const motions = await Promise.all(PRODUCTION_MOTIONS.map(async (definition) => {
      const asset = await parseAsset(new URL(`../public/${definition.path}`, import.meta.url));
      expect(asset.userData.vrmAnimations).toHaveLength(1);
      return [definition.id, asset.userData.vrmAnimations[0]];
    }));

    for (const avatarId of ["female", "male"]) {
      const asset = await parseAsset(
        new URL(`../public/models/${avatarId}.vrm`, import.meta.url),
      );
      const vrm = asset.userData.vrm;
      expect(vrm).toBeDefined();

      for (const [id, animation] of motions) {
        const clip = THREE_VRM_PLAYBACK.createClip(id, animation, vrm);
        expect(clip.duration).toBeGreaterThan(0);
        expect(clip.tracks).toHaveLength(53);
        expect(clip.tracks.every((track) =>
          Number.isFinite(track.times[0]) &&
          Number.isFinite(track.times.at(-1)) &&
          [...track.values].every(Number.isFinite)
        )).toBe(true);
      }
    }
  }, 30_000);
});

async function parseAsset(url) {
  const loader = new GLTFLoader();
  loader.register((parser) => new VRMLoaderPlugin(parser));
  loader.register((parser) => new VRMAnimationLoaderPlugin(parser));
  const bytes = await readFile(url);
  const data = bytes.buffer.slice(
    bytes.byteOffset,
    bytes.byteOffset + bytes.byteLength,
  );
  return loader.parseAsync(data, new URL("./", url).href);
}
