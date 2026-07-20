import { mkdir, mkdtemp, rm, symlink, writeFile } from "node:fs/promises";
import { spawnSync } from "node:child_process";
import { dirname, join } from "node:path";
import { tmpdir } from "node:os";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";
import manifest from "../asset-manifest.json" with { type: "json" };
import {
  loadManifest,
  productionAssetPaths,
  renderArtifacts,
  renderCatalog,
  validateManifest,
} from "./sync-asset-manifest.mjs";

const characterDirectory = fileURLToPath(new URL("..", import.meta.url));
const syncScript = join(characterDirectory, "scripts", "sync-asset-manifest.mjs");

const productionIds = [
  "standing_idle", "standing_greeting", "quick_formal_bow", "thankful",
  "weight_shift", "neck_stretching", "looking_down", "look_around",
  "shoulder_rubbing", "happy", "looking_behind", "listening_to_music",
  "texting", "bashful", "thinking", "excited",
  "acknowledging", "nod", "head_nod_yes", "lengthy_head_nod",
  "relieved_sigh", "head_shake", "shaking_head_no", "reacting", "pouting",
  "fist_pump", "clapping", "arms_dance",
];

describe("asset manifest", () => {
  it("contains one persistent idle, twenty eight production motions, and four quarantines", () => {
    expect(validateManifest(manifest)).toEqual([]);
    expect(manifest.motions.filter(({ availability }) => availability === "production")
      .map(({ id }) => id)).toEqual(productionIds);
    expect(manifest.motions.filter(({ availability }) => availability === "quarantined")
      .map(({ id }) => id)).toEqual([
        "hand_raising",
        "victory",
        "snake_dance",
        "idle_transition",
      ]);
    expect(manifest.motions.filter(({ role, availability }) =>
      role === "persistent" && availability === "production"
    ).map(({ id }) => id)).toEqual(["standing_idle"]);
  });

  it("renders a stable const catalog", () => {
    expect(renderCatalog(manifest)).toContain("export const GENERATED_MOTIONS");
    expect(renderCatalog(manifest)).toContain('id: "standing_idle"');
    expect(renderCatalog(manifest)).toContain('id: "idle_transition"');
  });

  it("renders exact production packaging artifacts", () => {
    const artifacts = renderArtifacts(manifest, "fixture-hash");
    expect(artifacts.catalogAssetsShell).toContain("manifest_sha256='fixture-hash'");
    expect(artifacts.xcodeInputs).toContain(
      "$(SRCROOT)/Character/public/motions-v2/Standard Idle.vrma",
    );
    expect(artifacts.xcodeOutputs).not.toContain("Idle Transition.vrma");
    expect(artifacts.xcodeInputs).not.toContain("Hand Raising.vrma");
    expect(artifacts.xcodeOutputs).not.toContain("Hand Raising.vrma");
    expect(artifacts.xcodeInputs).not.toContain("Victory.vrma");
    expect(artifacts.xcodeOutputs).not.toContain("Victory.vrma");
    expect(artifacts.xcodeInputs).not.toContain("snake_hip_hop_dance.vrma");
    expect(artifacts.xcodeOutputs).not.toContain("snake_hip_hop_dance.vrma");
    expect(productionAssetPaths(manifest)).toHaveLength(30);
  });

  it("structurally validates every production motion", async () => {
    const { validateProductionMotionAssets } = await import("./validate-motion-assets.mjs");

    await expect(validateProductionMotionAssets()).resolves.toBe(28);
  }, 30_000);

  it("reports invalid manifest records deterministically", () => {
    expect(validateManifest({
      avatars: [{ id: "Female", label: "Female", path: "models/../female.vrm" }],
      motions: [{
        id: "standing_idle",
        label: "Idle",
        path: "motions/idle.vrma",
        role: "persistent",
        loop: "once",
        availability: "production",
        unexpected: true,
      }],
    })).toEqual([
      'avatars[0].id must match ^[a-z][a-z0-9_]*$',
      'avatars[0].path must not contain . or .. segments',
      'motions[0] has unknown key "unexpected"',
      'motions[0] role "persistent" must use loop "repeat"',
    ]);
  });

  it("reports duplicate IDs and paths", () => {
    const duplicateId = structuredClone(manifest);
    duplicateId.motions[1].id = "standing_idle";
    const duplicatePath = structuredClone(manifest);
    duplicatePath.motions[1].path = "motions-v2/Standard Idle.vrma";

    expect(validateManifest(duplicateId)).toContain(
      'duplicate motion id: "standing_idle" at index 1',
    );
    expect(validateManifest(duplicatePath)).toContain(
      'duplicate motion path: "motions-v2/Standard Idle.vrma" at index 1',
    );
  });

  it("rejects an invalid production persistent set", () => {
    const invalidPersistentSet = structuredClone(manifest);
    invalidPersistentSet.motions[0].id = "alternate_idle";

    expect(validateManifest(invalidPersistentSet)).toContain(
      "production persistent motions must be exactly standing_idle",
    );
  });

  it("rejects nonproduction persistent motions", () => {
    const nonproductionPersistent = structuredClone(manifest);
    nonproductionPersistent.motions[0].availability = "quarantined";

    expect(validateManifest(nonproductionPersistent)).toEqual(expect.arrayContaining([
      "motions[0] persistent motions must be production",
      "production persistent motions must be exactly standing_idle",
    ]));
  });

  it.each(["directory", "symlink"])("loadManifest rejects a %s source", async (kind) => {
    const fixture = await createManifestFixture(kind);

    try {
      expect(() => loadManifest(fixture.options)).toThrow(
        `avatar source must be a regular nonsymlink file: ${fixture.invalidPath}`,
      );
    } finally {
      await rm(fixture.directory, { force: true, recursive: true });
    }
  });

  it.each([
    { arguments: ["unexpected"] },
    { arguments: ["--check", "unexpected"] },
    { arguments: ["--unexpected"] },
  ])("rejects unsupported CLI arguments: $arguments", ({ arguments: arguments_ }) => {
    const result = spawnSync(process.execPath, [syncScript, ...arguments_], {
      cwd: characterDirectory,
      encoding: "utf8",
    });

    expect(result.status).not.toBe(0);
    expect(result.stderr).toContain(
      "Usage: node scripts/sync-asset-manifest.mjs [--check]",
    );
  });
});

async function createManifestFixture(kind) {
  const directory = await mkdtemp(join(tmpdir(), "asset-manifest-"));
  const publicDirectory = join(directory, "public");
  const fixtureManifest = structuredClone(manifest);
  const invalidPath = "models/invalid.vrm";
  fixtureManifest.avatars[0].path = invalidPath;

  for (const record of [...fixtureManifest.avatars, ...fixtureManifest.motions]) {
    const sourcePath = join(publicDirectory, record.path);
    await mkdir(dirname(sourcePath), { recursive: true });
    if (record.path !== invalidPath) {
      await writeFile(sourcePath, "fixture");
    }
  }

  const invalidSourcePath = join(publicDirectory, invalidPath);
  if (kind === "directory") {
    await mkdir(invalidSourcePath);
  } else {
    const targetPath = join(dirname(invalidSourcePath), "target.vrm");
    await writeFile(targetPath, "fixture");
    await symlink("target.vrm", invalidSourcePath);
  }

  const manifestPath = join(directory, "asset-manifest.json");
  await writeFile(manifestPath, JSON.stringify(fixtureManifest));
  return { directory, invalidPath, options: { manifestPath, publicDirectory } };
}
