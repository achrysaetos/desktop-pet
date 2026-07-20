import { mkdir, mkdtemp, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { afterEach, describe, expect, it } from "vitest";

import {
  compileMotionManifest,
  generatedMotionFiles,
  keyframeEndpoints,
  validateVrma,
  validateMotionManifest,
} from "./generate-motion-catalog.mjs";

const temporaryDirectories = [];

afterEach(async () => {
  await Promise.all(temporaryDirectories.splice(0).map((path) =>
    rm(path, { force: true, recursive: true })
  ));
});

describe("motion manifest compiler", () => {
  it("validates all 52 canonical assets and derives the locked release cohorts", async () => {
    const characterRoot = new URL("../", import.meta.url);
    const manifest = JSON.parse(
      await readFile(new URL("../motion-manifest.json", import.meta.url), "utf8"),
    );

    const result = await validateMotionManifest(manifest, characterRoot);

    expect(result.motions).toHaveLength(52);
    expect(result.production).toHaveLength(7);
    expect(result.auditionOnly).toHaveLength(38);
    expect(result.quarantined).toHaveLength(7);
    expect(result.quarantined.map(({ path }) => path)).toEqual([
      "motions-v2/Idle Transition.vrma",
      "motions/standing_idle.vrma",
      "motions/talking.vrma",
      "motions/thoughtful_head_nod.vrma",
      "motions/thoughtful_head_shake.vrma",
      "motions/arms_hip_hop_dance.vrma",
      "motions/snake_hip_hop_dance.vrma",
    ]);
    expect(result.production.map(({ id }) => id)).toEqual([
      "breathing_idle",
      "acknowledging",
      "fist_pump",
      "hand_raising",
      "thinking",
      "thoughtful_head_shake",
      "weight_shift",
    ]);
    expect(result.production.every(({ reducedMotionSafe }) => !reducedMotionSafe)).toBe(true);
  });

  it("generates TypeScript cohorts, a line allowlist, and exact Xcode lists", async () => {
    const characterRoot = new URL("../", import.meta.url);
    const manifest = JSON.parse(
      await readFile(new URL("../motion-manifest.json", import.meta.url), "utf8"),
    );
    const compiled = await validateMotionManifest(manifest, characterRoot);

    const generated = generatedMotionFiles(compiled);

    expect(generated.get("src/productionMotionCatalog.generated.ts")).toContain(
      "export const PRODUCTION_MOTIONS",
    );
    expect(generated.get("src/productionMotionCatalog.generated.ts")).not.toContain(
      "Bashful.vrma",
    );
    expect(generated.get("src/developmentMotionCatalog.generated.ts")).toContain(
      "export type AuditionOnlyMotionId",
    );
    expect(generated.get("src/developmentMotionCatalog.generated.ts")).toContain(
      "export const DEVELOPMENT_MOTIONS",
    );
    expect(generated.get("src/quarantinedMotionCatalog.generated.ts")).toContain(
      "export const QUARANTINED_MOTIONS",
    );
    expect(generated.get("production-motion-assets.txt")?.trim().split("\n")).toEqual(
      compiled.production.map(({ path }) => path),
    );
    expect(generated.get("XcodeCharacterInputs.xcfilelist")).toContain(
      "$(SRCROOT)/Character/public/motions-v2/Breathing Idle.vrma",
    );
    expect(generated.get("XcodeCharacterOutputs.xcfilelist")).toContain(
      "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character/motions-v2/Weight Shift.vrma",
    );
  });

  it("detects generated-file drift without rewriting it", async () => {
    const sourceRoot = new URL("../", import.meta.url);
    const fixture = await makeOutputFixture();

    await compileMotionManifest({
      characterRoot: sourceRoot,
      outputRoot: fixture,
      write: true,
    });
    await writeFile(
      new URL("src/productionMotionCatalog.generated.ts", fixture),
      "stale\n",
    );

    await expect(
      compileMotionManifest({
        characterRoot: sourceRoot,
        outputRoot: fixture,
        write: false,
      }),
    ).rejects.toThrow("Generated motion catalog is stale");
    expect(
      await readFile(
        new URL("src/productionMotionCatalog.generated.ts", fixture),
        "utf8",
      ),
    ).toBe("stale\n");
  });

  it.each([
    ["unknown field", (manifest) => { manifest.motions[0].label = "forbidden"; }],
    ["duplicate ID", (manifest) => { manifest.motions[1].id = manifest.motions[0].id; }],
    ["duplicate path", (manifest) => { manifest.motions[1].path = manifest.motions[0].path; }],
    ["absolute path", (manifest) => { manifest.motions[0].path = "/tmp/bad.vrma"; }],
    ["traversal path", (manifest) => { manifest.motions[0].path = "../bad.vrma"; }],
    ["URL path", (manifest) => { manifest.motions[0].path = "https://example.com/bad.vrma"; }],
    ["wrong extension", (manifest) => { manifest.motions[0].path = "motions-v2/bad.glb"; }],
    ["invalid idle loop", (manifest) => { manifest.motions[0].loop = "once"; }],
    ["invalid reduced-motion value", (manifest) => { manifest.motions[0].reducedMotionSafe = "false"; }],
  ])("rejects an invalid manifest with a %s", async (_label, mutate) => {
    const manifest = validFixtureManifest();
    mutate(manifest);

    await expect(
      validateMotionManifest(manifest, new URL("file:///tmp/character-fixture/"), {
        validateReleaseCounts: false,
        validateAssets: false,
      }),
    ).rejects.toThrow();
  });

  it("rejects a symlinked motion asset", async () => {
    const root = await mkdtemp(join(tmpdir(), "desktop-pet-motion-manifest-"));
    temporaryDirectories.push(root);
    await mkdir(join(root, "public"));
    await writeFile(join(root, "real.vrma"), "asset");
    await symlink(join(root, "real.vrma"), join(root, "public/linked.vrma"));
    const manifest = validFixtureManifest();
    manifest.motions[0].path = "linked.vrma";

    await expect(
      validateMotionManifest(manifest, new URL(`file://${root}/`), {
        validateReleaseCounts: false,
      }),
    ).rejects.toThrow("symlink");
  });

  it("rejects a physical VRMA asset omitted from the manifest", async () => {
    await expect(
      validateMotionManifest(
        validFixtureManifest(),
        new URL("file:///tmp/character-fixture/"),
        {
          physicalAssetPaths: ["idle.vrma", "gesture.vrma", "untracked.vrma"],
          validateAssets: false,
          validateReleaseCounts: false,
        },
      ),
    ).rejects.toThrow("untracked.vrma");
  });

  it("rejects a humanoid translation channel on a non-hips bone", async () => {
    const source = await readFile(
      new URL("../public/motions-v2/Breathing Idle.vrma", import.meta.url),
    );
    const invalid = rewriteGlbJson(source, (json) => {
      const extension = json.extensions.VRMC_vrm_animation;
      const hips = extension.humanoid.humanBones.hips.node;
      const spine = extension.humanoid.humanBones.spine.node;
      const channel = json.animations[0].channels.find(({ target }) =>
        target.node === hips && target.path === "translation"
      );
      channel.target.node = spine;
    });

    expect(() => validateVrma(invalid, "invalid.vrma")).toThrow(
      "non-hips humanoid translation",
    );
  });

  it("uses CUBICSPLINE key values instead of their in/out tangents for root gates", () => {
    const endpoints = keyframeEndpoints([
      [100, 100, 100],
      [1, 2, 3],
      [200, 200, 200],
      [-300, -300, -300],
      [4, 5, 6],
      [400, 400, 400],
    ], "CUBICSPLINE");

    expect(endpoints).toEqual({
      first: [1, 2, 3],
      last: [4, 5, 6],
    });
  });
});

function validFixtureManifest() {
  return {
    version: 1,
    motions: [{
      id: "idle",
      path: "idle.vrma",
      role: "idle",
      loop: "repeat",
      availability: "productionPrimary",
      reducedMotionSafe: false,
    }, {
      id: "gesture",
      path: "gesture.vrma",
      role: "gesture",
      loop: "once",
      availability: "auditionOnly",
      reducedMotionSafe: false,
    }],
  };
}

async function makeOutputFixture() {
  const root = await mkdtemp(join(tmpdir(), "desktop-pet-motion-compiler-"));
  temporaryDirectories.push(root);
  const fixture = new URL(`file://${root}/`);
  return fixture;
}

function rewriteGlbJson(buffer, mutate) {
  const originalJsonLength = buffer.readUInt32LE(12);
  const json = JSON.parse(
    buffer.subarray(20, 20 + originalJsonLength).toString("utf8").replace(/[\0 ]+$/u, ""),
  );
  mutate(json);
  const encoded = Buffer.from(JSON.stringify(json), "utf8");
  const paddedLength = Math.ceil(encoded.length / 4) * 4;
  const jsonChunk = Buffer.alloc(paddedLength, 0x20);
  encoded.copy(jsonChunk);
  const binaryHeaderOffset = 20 + originalJsonLength;
  const binaryLength = buffer.readUInt32LE(binaryHeaderOffset);
  const binary = buffer.subarray(binaryHeaderOffset + 8, binaryHeaderOffset + 8 + binaryLength);
  const result = Buffer.alloc(12 + 8 + paddedLength + 8 + binaryLength);
  result.writeUInt32LE(0x46546c67, 0);
  result.writeUInt32LE(2, 4);
  result.writeUInt32LE(result.length, 8);
  result.writeUInt32LE(paddedLength, 12);
  result.writeUInt32LE(0x4e4f534a, 16);
  jsonChunk.copy(result, 20);
  const next = 20 + paddedLength;
  result.writeUInt32LE(binaryLength, next);
  result.writeUInt32LE(0x004e4942, next + 4);
  binary.copy(result, next + 8);
  return result;
}
