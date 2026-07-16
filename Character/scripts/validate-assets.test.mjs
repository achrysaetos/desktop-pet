import { createHash } from "node:crypto";
import { mkdtemp, mkdir, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

import {
  AssetValidationError,
  validateProductionAssets,
} from "./validate-assets.mjs";

const AVATARS = ["female", "male"];
const MOTIONS = [
  "standing_idle",
  "talking",
  "arms_hip_hop_dance",
  "snake_hip_hop_dance",
  "thoughtful_head_nod",
  "thoughtful_head_shake",
];

describe("production asset validation", () => {
  it("accepts an exact, self-contained and redistributable asset set", async () => {
    const fixture = await makeFixture();

    const result = await validateProductionAssets({
      manifestPath: fixture.manifestPath,
      assetsRoot: fixture.assetsRoot,
      maximumBytes: 25_000_000,
    });

    expect(result.avatarIDs).toEqual(AVATARS);
    expect(result.motionIDs).toEqual(MOTIONS);
    expect(result.totalBytes).toBeGreaterThan(0);
  });

  it("rejects manifest rights that do not permit redistribution and modification", async () => {
    const fixture = await makeFixture({
      mutateManifest: (manifest) => {
        manifest.avatars[0].rights.allowModification = false;
      },
    });

    await expect(
      validateProductionAssets({
        manifestPath: fixture.manifestPath,
        assetsRoot: fixture.assetsRoot,
        maximumBytes: 25_000_000,
      }),
    ).rejects.toThrowError(
      new AssetValidationError(
        "avatars[0].rights must allow redistribution and modification",
      ),
    );
  });

  it("rejects embedded avatar restrictions and external resources", async () => {
    const restricted = await makeFixture({
      avatarMetadata: {
        allowRedistribution: false,
        modification: "prohibited",
      },
    });

    await expect(
      validateProductionAssets({
        manifestPath: restricted.manifestPath,
        assetsRoot: restricted.assetsRoot,
        maximumBytes: 25_000_000,
      }),
    ).rejects.toThrow(/embedded metadata forbids redistribution/);

    const external = await makeFixture({ externalResource: true });

    await expect(
      validateProductionAssets({
        manifestPath: external.manifestPath,
        assetsRoot: external.assetsRoot,
        maximumBytes: 25_000_000,
      }),
    ).rejects.toThrow(/external resource URI/);
  });

  it("rejects incomplete sets, digest mismatches, traversal, and the byte ceiling", async () => {
    const incomplete = await makeFixture({
      mutateManifest: (manifest) => manifest.motions.pop(),
    });

    await expect(
      validateProductionAssets({
        manifestPath: incomplete.manifestPath,
        assetsRoot: incomplete.assetsRoot,
        maximumBytes: 25_000_000,
      }),
    ).rejects.toThrow(/exact motion IDs/);

    const digestMismatch = await makeFixture({
      mutateManifest: (manifest) => {
        manifest.avatars[0].sha256 = "0".repeat(64);
      },
    });

    await expect(
      validateProductionAssets({
        manifestPath: digestMismatch.manifestPath,
        assetsRoot: digestMismatch.assetsRoot,
        maximumBytes: 25_000_000,
      }),
    ).rejects.toThrow(/SHA-256 mismatch/);

    const traversal = await makeFixture({
      mutateManifest: (manifest) => {
        manifest.avatars[0].file = "../female.vrm";
      },
    });

    await expect(
      validateProductionAssets({
        manifestPath: traversal.manifestPath,
        assetsRoot: traversal.assetsRoot,
        maximumBytes: 25_000_000,
      }),
    ).rejects.toThrow(/must remain inside the production asset root/);

    const oversized = await makeFixture();

    await expect(
      validateProductionAssets({
        manifestPath: oversized.manifestPath,
        assetsRoot: oversized.assetsRoot,
        maximumBytes: 1,
      }),
    ).rejects.toThrow(/must be less than 1 bytes/);
  });
});

async function makeFixture(options = {}) {
  const root = await mkdtemp(join(tmpdir(), "desktop-pet-assets-"));
  const assetsRoot = join(root, "ProductionAssets");
  const modelsDirectory = join(assetsRoot, "models");
  const motionsDirectory = join(assetsRoot, "motions");
  await mkdir(modelsDirectory, { recursive: true });
  await mkdir(motionsDirectory, { recursive: true });

  const avatars = [];
  for (const id of AVATARS) {
    const file = `models/${id}.vrm`;
    const body = makeGlb({
      assetType: "avatar",
      metadata: options.avatarMetadata,
      externalResource: options.externalResource,
    });
    await writeFile(join(assetsRoot, file), body);
    avatars.push(manifestEntry(id, file, body));
  }

  const motions = [];
  for (const id of MOTIONS) {
    const file = `motions/${id}.vrma`;
    const body = makeGlb({ assetType: "motion" });
    await writeFile(join(assetsRoot, file), body);
    motions.push(manifestEntry(id, file, body));
  }

  const manifest = { schemaVersion: 1, avatars, motions };
  options.mutateManifest?.(manifest);
  const manifestPath = join(assetsRoot, "production-assets.json");
  await writeFile(manifestPath, JSON.stringify(manifest));

  return { assetsRoot, manifestPath };
}

function manifestEntry(id, file, body) {
  return {
    id,
    file,
    sha256: createHash("sha256").update(body).digest("hex"),
    attribution: `Credit for ${id}`,
    provenance: `https://example.invalid/licenses/${id}`,
    license: "Example-Redistributable",
    rights: { allowRedistribution: true, allowModification: true },
  };
}

function makeGlb({ assetType, metadata, externalResource = false }) {
  const json =
    assetType === "avatar"
      ? {
          asset: { version: "2.0" },
          extensionsUsed: [
            "VRMC_vrm",
            "VRMC_springBone",
            "VRMC_materials_mtoon",
          ],
          extensions: {
            VRMC_vrm: {
              specVersion: "1.0",
              humanoid: { humanBones: { hips: { node: 0 } } },
              expressions: { preset: {} },
              lookAt: { type: "bone" },
              meta: {
                allowRedistribution: true,
                modification: "allowModification",
                ...metadata,
              },
            },
            VRMC_springBone: { specVersion: "1.0" },
          },
          nodes: [{}],
          buffers: externalResource ? [{ uri: "avatar.bin", byteLength: 0 }] : [],
        }
      : {
          asset: { version: "2.0" },
          extensionsUsed: ["VRMC_vrm_animation"],
          extensions: {
            VRMC_vrm_animation: {
              specVersion: "1.0",
              humanoid: { humanBones: { hips: { node: 0 } } },
            },
          },
          nodes: [{}],
          buffers: [],
        };

  const jsonBytes = Buffer.from(JSON.stringify(json));
  const paddedLength = Math.ceil(jsonBytes.length / 4) * 4;
  const jsonChunk = Buffer.alloc(paddedLength, 0x20);
  jsonBytes.copy(jsonChunk);
  const glb = Buffer.alloc(20 + paddedLength);
  glb.writeUInt32LE(0x46546c67, 0);
  glb.writeUInt32LE(2, 4);
  glb.writeUInt32LE(glb.length, 8);
  glb.writeUInt32LE(paddedLength, 12);
  glb.writeUInt32LE(0x4e4f534a, 16);
  jsonChunk.copy(glb, 20);
  return glb;
}
