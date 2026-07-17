import { mkdtemp, mkdir, readFile, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

import { describe, expect, it } from "vitest";

import { stageManifestAssets } from "./stage-assets.mjs";

describe("production asset staging", () => {
  it("copies only regular files listed by the manifest", async () => {
    const fixture = await makeFixture();

    await stageManifestAssets(fixture);

    await expect(readFile(join(fixture.outputRoot, "models/female.vrm"), "utf8"))
      .resolves.toBe("avatar");
    await expect(readFile(join(fixture.outputRoot, "motions/idle.vrma"), "utf8"))
      .resolves.toBe("motion");
    await expect(readFile(join(fixture.outputRoot, "unlisted.txt"), "utf8"))
      .rejects.toThrow();
  });

  it("rejects traversal and symbolic links even after validation", async () => {
    const traversal = await makeFixture({ avatarFile: "../outside.vrm" });
    await expect(stageManifestAssets(traversal)).rejects.toThrow(/inside the asset root/);

    const linked = await makeFixture();
    await symlink(
      join(linked.assetsRoot, "models/female.vrm"),
      join(linked.assetsRoot, "models/linked.vrm"),
    );
    await writeManifest(linked.manifestPath, "models/linked.vrm");
    await expect(stageManifestAssets(linked)).rejects.toThrow(/regular, non-symbolic file/);
  });
});

async function makeFixture({ avatarFile = "models/female.vrm" } = {}) {
  const root = await mkdtemp(join(tmpdir(), "character-stage-"));
  const assetsRoot = join(root, "assets");
  const outputRoot = join(root, "output");
  const manifestPath = join(assetsRoot, "production-assets.json");
  await mkdir(join(assetsRoot, "models"), { recursive: true });
  await mkdir(join(assetsRoot, "motions"), { recursive: true });
  await writeFile(join(assetsRoot, "models/female.vrm"), "avatar");
  await writeFile(join(assetsRoot, "motions/idle.vrma"), "motion");
  await writeFile(join(assetsRoot, "unlisted.txt"), "private");
  await writeFile(join(root, "outside.vrm"), "outside");
  await writeManifest(manifestPath, avatarFile);
  return { manifestPath, assetsRoot, outputRoot };
}

async function writeManifest(manifestPath, avatarFile) {
  await writeFile(
    manifestPath,
    JSON.stringify({
      schemaVersion: 1,
      avatars: [{ id: "female", file: avatarFile }],
      motions: [{ id: "standing_idle", file: "motions/idle.vrma" }],
    }),
  );
}
