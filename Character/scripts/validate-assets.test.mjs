import { createHash } from "node:crypto";
import { mkdtemp, mkdir, readFile, symlink, unlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { VRMLoaderPlugin } from "@pixiv/three-vrm";
import { describe, expect, it } from "vitest";

import {
  ACCEPTED_VRM_LICENSE_URLS,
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
const REQUIRED_HUMAN_BONES = [
  "hips",
  "spine",
  "head",
  "leftUpperLeg",
  "leftLowerLeg",
  "leftFoot",
  "rightUpperLeg",
  "rightLowerLeg",
  "rightFoot",
  "leftUpperArm",
  "leftLowerArm",
  "leftHand",
  "rightUpperArm",
  "rightLowerArm",
  "rightHand",
];

describe("production asset validation", () => {
  it("matches the pinned VRM loader license policy", () => {
    const plugin = new VRMLoaderPlugin({ json: { extensionsUsed: [] } });

    expect(ACCEPTED_VRM_LICENSE_URLS).toEqual(plugin.metaPlugin.acceptLicenseUrls);
  });

  it("wires validation into the explicit Release build", async () => {
    const packageJSON = JSON.parse(
      await readFile(new URL("../package.json", import.meta.url), "utf8"),
    );

    expect(packageJSON.scripts["build:release"]).toBe(
      "npm run validate:assets && npm run build -- --mode production",
    );
  });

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

  it("rejects metadata shells and duplicate binary content", async () => {
    const missingExpressions = await makeFixture({
      mutateAvatarGLTF: (gltf) => {
        gltf.extensions.VRMC_vrm.expressions = { preset: {} };
      },
    });

    await expect(
      validateProductionAssets({
        manifestPath: missingExpressions.manifestPath,
        assetsRoot: missingExpressions.assetsRoot,
      }),
    ).rejects.toThrow(/required facial expression presets/);

    const animationless = await makeFixture({
      mutateMotionGLTF: (gltf) => {
        gltf.animations = [];
      },
    });

    await expect(
      validateProductionAssets({
        manifestPath: animationless.manifestPath,
        assetsRoot: animationless.assetsRoot,
      }),
    ).rejects.toThrow(/at least one animation channel/);

    const duplicated = await makeFixture({
      mutateManifest: (manifest) => {
        manifest.motions[1].file = manifest.motions[0].file;
        manifest.motions[1].sha256 = manifest.motions[0].sha256;
      },
    });

    await expect(
      validateProductionAssets({
        manifestPath: duplicated.manifestPath,
        assetsRoot: duplicated.assetsRoot,
      }),
    ).rejects.toThrow(/must reference unique files and binary content/);
  });

  it("rejects incomplete humanoids, invalid spring joints, broken animation accessors, and unknown rights", async () => {
    const missingBone = await makeFixture({
      mutateAvatarGLTF: (gltf) => {
        delete gltf.extensions.VRMC_vrm.humanoid.humanBones.head;
      },
    });
    await expectValidationFailure(missingBone, /missing required humanoid bone head/);

    const invalidSpring = await makeFixture({
      mutateAvatarGLTF: (gltf) => {
        gltf.extensions.VRMC_springBone.springs[0].joints[0].node = 9_999;
      },
    });
    await expectValidationFailure(invalidSpring, /invalid spring-bone joint node/);

    const missingSpringValue = await makeFixture({
      mutateAvatarGLTF: (gltf) => {
        delete gltf.extensions.VRMC_springBone.springs[0].joints[0].stiffness;
      },
    });
    await expectValidationFailure(missingSpringValue, /missing required spring-bone joint values/);

    const invalidSampler = await makeFixture({
      mutateMotionGLTF: (gltf) => {
        gltf.animations[0].samplers[0].output = 99;
      },
    });
    await expectValidationFailure(invalidSampler, /invalid animation accessor index/);

    const undeclaredBytes = await makeFixture({
      mutateMotionGLTF: (gltf) => {
        gltf.buffers[0].byteLength = 8;
      },
    });
    await expectValidationFailure(undeclaredBytes, /out-of-bounds animation data/);

    const nonHumanoidTarget = await makeFixture({
      mutateMotionGLTF: (gltf) => {
        gltf.nodes.push({ name: "prop" });
        gltf.animations[0].channels[0].target.node = gltf.nodes.length - 1;
      },
    });
    await expectValidationFailure(nonHumanoidTarget, /must target a mapped humanoid node/);

    const invalidRights = await makeFixture({
      avatarMetadata: { modification: "denyModification" },
    });
    await expectValidationFailure(invalidRights, /must explicitly allow modification/);

    const loaderIncompatibleLicense = await makeFixture({
      avatarMetadata: { licenseUrl: "https://example.invalid/license" },
    });
    await expectValidationFailure(loaderIncompatibleLicense, /license URL is not accepted/);
  });

  it("rejects absolute paths, symlinks, malformed containers, and missing embedded rights", async () => {
    const absolute = await makeFixture({
      mutateManifest: (manifest) => {
        manifest.avatars[0].file = "/tmp/female.vrm";
      },
    });
    await expectValidationFailure(absolute, /must remain inside/);

    const linked = await makeFixture({ symlinkAvatar: true });
    await expectValidationFailure(linked, /regular, non-symbolic file/);

    const malformed = await makeFixture({ malformedAvatar: true });
    await expectValidationFailure(malformed, /valid GLB 2.0 container/);

    const missingRights = await makeFixture({
      mutateAvatarGLTF: (gltf) => {
        delete gltf.extensions.VRMC_vrm.meta.allowRedistribution;
      },
    });
    await expectValidationFailure(missingRights, /must explicitly allow redistribution/);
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
    const body =
      options.malformedAvatar && id === "female"
        ? Buffer.from("not-a-glb")
        : makeGlb({
            assetType: "avatar",
            assetID: id,
            metadata: options.avatarMetadata,
            externalResource: options.externalResource,
            mutateGLTF: options.mutateAvatarGLTF,
          });
    await writeFile(join(assetsRoot, file), body);
    avatars.push(manifestEntry(id, file, body));
  }

  const motions = [];
  for (const id of MOTIONS) {
    const file = `motions/${id}.vrma`;
    const body = makeGlb({
      assetType: "motion",
      assetID: id,
      mutateGLTF: options.mutateMotionGLTF,
    });
    await writeFile(join(assetsRoot, file), body);
    motions.push(manifestEntry(id, file, body));
  }

  const manifest = { schemaVersion: 1, avatars, motions };
  options.mutateManifest?.(manifest);
  const manifestPath = join(assetsRoot, "production-assets.json");
  await writeFile(manifestPath, JSON.stringify(manifest));

  if (options.symlinkAvatar) {
    const target = join(modelsDirectory, "female-real.vrm");
    const link = join(modelsDirectory, "female.vrm");
    await writeFile(target, await readFile(link));
    await unlink(link);
    await symlink(target, link);
  }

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

function makeGlb({ assetType, assetID, metadata, externalResource = false, mutateGLTF }) {
  const humanBones = Object.fromEntries(
    REQUIRED_HUMAN_BONES.map((bone, index) => [bone, { node: index }]),
  );
  const nodes = REQUIRED_HUMAN_BONES.map((name) => ({ name }));
  const motionBinary = Buffer.alloc(40);
  motionBinary.writeFloatLE(0, 0);
  motionBinary.writeFloatLE(1, 4);
  motionBinary.writeFloatLE(1, 20);
  const json =
    assetType === "avatar"
      ? {
          asset: { version: "2.0", generator: `test-${assetID}` },
          extensionsUsed: [
            "VRMC_vrm",
            "VRMC_springBone",
            "VRMC_materials_mtoon",
          ],
          extensions: {
            VRMC_vrm: {
              specVersion: "1.0",
              humanoid: { humanBones },
              expressions: { preset: {} },
              lookAt: { type: "bone" },
              meta: {
                name: "Test avatar",
                authors: ["Test author"],
                licenseUrl: "https://vrm.dev/licenses/1.0/",
                allowRedistribution: true,
                modification: "allowModification",
                ...metadata,
              },
            },
            VRMC_springBone: {
              specVersion: "1.0",
              springs: [
                {
                  name: "hair",
                  joints: [
                    {
                      node: 0,
                      hitRadius: 0.01,
                      stiffness: 1,
                      gravityPower: 0,
                      dragForce: 0.4,
                    },
                    {
                      node: 1,
                      hitRadius: 0.01,
                      stiffness: 1,
                      gravityPower: 0,
                      dragForce: 0.4,
                    },
                  ],
                },
              ],
            },
          },
          materials: [{ extensions: { VRMC_materials_mtoon: {} } }],
          nodes,
          meshes: [{ primitives: [{ attributes: { POSITION: 0 } }] }],
          accessors: [{}],
          buffers: externalResource ? [{ uri: "avatar.bin", byteLength: 0 }] : [],
        }
      : {
          asset: { version: "2.0", generator: `test-${assetID}` },
          extensionsUsed: ["VRMC_vrm_animation"],
          extensions: {
            VRMC_vrm_animation: {
              specVersion: "1.0",
              humanoid: { humanBones },
            },
          },
          nodes,
          buffers: [{ byteLength: motionBinary.byteLength }],
          bufferViews: [
            { buffer: 0, byteOffset: 0, byteLength: 8 },
            { buffer: 0, byteOffset: 8, byteLength: 32 },
          ],
          accessors: [
            {
              bufferView: 0,
              componentType: 5126,
              count: 2,
              type: "SCALAR",
              min: [0],
              max: [1],
            },
            { bufferView: 1, componentType: 5126, count: 2, type: "VEC4" },
          ],
          animations: [
            {
              channels: [{ sampler: 0, target: { node: 0, path: "rotation" } }],
              samplers: [{ input: 0, output: 1, interpolation: "LINEAR" }],
            },
          ],
        };

  if (assetType === "avatar") {
    json.extensions.VRMC_vrm.expressions.preset = {
      happy: { morphTargetBinds: [] },
      sad: { morphTargetBinds: [] },
      surprised: { morphTargetBinds: [] },
      blink: { morphTargetBinds: [] },
      aa: { morphTargetBinds: [] },
      ih: { morphTargetBinds: [] },
      ou: { morphTargetBinds: [] },
      ee: { morphTargetBinds: [] },
      oh: { morphTargetBinds: [] },
    };
    json.extensions.VRMC_vrm.lookAt = {
      type: "bone",
      offsetFromHeadBone: [0, 0.06, 0],
    };
  }
  mutateGLTF?.(json);

  const jsonBytes = Buffer.from(JSON.stringify(json));
  const paddedLength = Math.ceil(jsonBytes.length / 4) * 4;
  const jsonChunk = Buffer.alloc(paddedLength, 0x20);
  jsonBytes.copy(jsonChunk);
  const binary = assetType === "motion" ? motionBinary : undefined;
  const binaryChunkLength = binary === undefined ? 0 : 8 + binary.byteLength;
  const glb = Buffer.alloc(20 + paddedLength + binaryChunkLength);
  glb.writeUInt32LE(0x46546c67, 0);
  glb.writeUInt32LE(2, 4);
  glb.writeUInt32LE(glb.length, 8);
  glb.writeUInt32LE(paddedLength, 12);
  glb.writeUInt32LE(0x4e4f534a, 16);
  jsonChunk.copy(glb, 20);
  if (binary !== undefined) {
    const binaryHeaderOffset = 20 + paddedLength;
    glb.writeUInt32LE(binary.byteLength, binaryHeaderOffset);
    glb.writeUInt32LE(0x004e4942, binaryHeaderOffset + 4);
    binary.copy(glb, binaryHeaderOffset + 8);
  }
  return glb;
}

async function expectValidationFailure(fixture, expected) {
  await expect(
    validateProductionAssets({
      manifestPath: fixture.manifestPath,
      assetsRoot: fixture.assetsRoot,
    }),
  ).rejects.toThrow(expected);
}
