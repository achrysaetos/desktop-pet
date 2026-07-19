import { readFile } from "node:fs/promises";
import { fileURLToPath, pathToFileURL } from "node:url";
import { resolve } from "node:path";

import { createCharacterGltfLoader } from "../src/characterAssetLoader.mjs";
import { createCharacterAnimationClip } from "../src/vrmClipFactory.mjs";
import { loadValidatedManifest } from "./character-assets.mjs";
import {
  validateMotionAnimation,
  validateMotionPhysicalPolicy,
  validateRetargetedMotionClip,
} from "./motion-asset-validation.mjs";

const characterRoot = fileURLToPath(new URL("../", import.meta.url));

export async function validateMotionAssets({
  manifestPath = resolve(characterRoot, "motion-manifest.json"),
  publicRoot = resolve(characterRoot, "public"),
} = {}) {
  installNodeImageDecodeStub();
  const manifest = await loadValidatedManifest({ manifestPath, publicRoot });
  const loader = createCharacterGltfLoader();
  const avatars = new Map();
  for (const definition of manifest.avatars) {
    const asset = await parseFile(loader, resolve(publicRoot, definition.path));
    const vrm = asset.userData.vrm;
    if (vrm === null || typeof vrm !== "object" || vrm.humanoid === undefined) {
      throw new Error(`Avatar ${definition.id} did not contain a compatible VRM humanoid`);
    }
    avatars.set(definition.id, vrm);
  }

  let productionCompatible = 0;
  for (const definition of manifest.motions) {
    const asset = await parseFile(loader, resolve(publicRoot, definition.path));
    const animation = validateMotionAnimation(
      definition,
      asset.userData.vrmAnimations,
    );
    validateMotionPhysicalPolicy(definition, animation);
    if (definition.availability === "quarantined") {
      continue;
    }
    productionCompatible += 1;
    for (const [avatarId, vrm] of avatars) {
      const clip = createCharacterAnimationClip(definition.id, animation, vrm);
      validateRetargetedMotionClip(definition, avatarId, clip);
    }
  }

  return Object.freeze({
    avatars: avatars.size,
    motions: manifest.motions.length,
    productionCompatible,
  });
}

async function parseFile(loader, path) {
  const buffer = await readFile(path);
  const data = buffer.buffer.slice(
    buffer.byteOffset,
    buffer.byteOffset + buffer.byteLength,
  );
  return new Promise((resolveParse, rejectParse) => {
    loader.parse(data, `${pathToFileURL(path).href}/../`, resolveParse, rejectParse);
  });
}

function installNodeImageDecodeStub() {
  globalThis.self ??= globalThis;
  globalThis.createImageBitmap ??= async () => ({
    width: 1,
    height: 1,
    close() {},
  });
}

if (process.argv[1] !== undefined && import.meta.url === pathToFileURL(process.argv[1]).href) {
  validateMotionAssets().then(
    ({ avatars, motions, productionCompatible }) => {
      console.log(
        `Validated ${motions} motions (${productionCompatible} production-compatible) ` +
          `against ${avatars} avatars.`,
      );
    },
    (error) => {
      console.error(error instanceof Error ? error.message : error);
      process.exitCode = 1;
    },
  );
}
