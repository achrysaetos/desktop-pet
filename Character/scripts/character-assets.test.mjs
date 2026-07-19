import { execFile } from "node:child_process";
import {
  copyFile,
  mkdtemp,
  mkdir,
  readdir,
  readFile,
  rm,
  symlink,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { promisify } from "node:util";

import { afterEach, describe, expect, it } from "vitest";

import {
  copyManifestAssets,
  loadValidatedManifest,
  manifestAssetPaths,
  verifyExactAssetInventory,
} from "./character-assets.mjs";

const execFileAsync = promisify(execFile);
const temporaryDirectories = [];
const characterRoot = new URL("../", import.meta.url);
const manifestPath = new URL("../motion-manifest.json", import.meta.url);
const publicRoot = new URL("../public/", import.meta.url);

afterEach(async () => {
  await Promise.all(temporaryDirectories.splice(0).map((path) =>
    rm(path, { force: true, recursive: true })
  ));
});

describe("manifest-driven character assets", () => {
  it("loads and copies exactly the 54 catalog assets", async () => {
    const destinationRoot = await temporaryDirectory("desktop-pet-character-assets-");
    await rm(destinationRoot, { recursive: true });
    const manifest = await loadValidatedManifest({ manifestPath, publicRoot });

    expect(manifest.motions).toHaveLength(52);
    expect(manifestAssetPaths(manifest)).toHaveLength(54);
    await copyManifestAssets({ manifest, publicRoot, destinationRoot });

    expect(await listFiles(destinationRoot)).toEqual(manifestAssetPaths(manifest));
    await expect(verifyExactAssetInventory({
      manifest,
      publicRoot,
      destinationRoot,
    })).resolves.toBeUndefined();
  });

  it("rejects traversal before copying", async () => {
    const destinationRoot = join(
      await temporaryDirectory("desktop-pet-character-traversal-"),
      "destination",
    );
    const manifest = await loadValidatedManifest({ manifestPath, publicRoot });

    await expect(copyManifestAssets({
      manifest: withPath(manifest, "../escape.vrma"),
      publicRoot,
      destinationRoot,
    })).rejects.toThrow("unsafe asset path");
  });

  it("rejects a symlinked catalog source", async () => {
    const root = await temporaryDirectory("desktop-pet-character-source-safety-");
    const fixturePublic = join(root, "public");
    const fixtureManifest = join(root, "motion-manifest.json");
    await copyManifestFixture(fixturePublic, fixtureManifest);
    const manifest = await loadValidatedManifest({
      manifestPath: fixtureManifest,
      publicRoot: fixturePublic,
    });
    const source = join(fixturePublic, ...manifestAssetPaths(manifest)[0].split("/"));
    await rm(source);
    await symlink(join(root, "missing"), source);

    await expect(copyManifestAssets({
      manifest,
      publicRoot: fixturePublic,
      destinationRoot: join(root, "destination"),
    })).rejects.toThrow(/symlink|regular file/);
  });

  it("rejects a FIFO catalog source", async () => {
    const root = await temporaryDirectory("desktop-pet-character-fifo-source-");
    const fixturePublic = join(root, "public");
    const fixtureManifest = join(root, "motion-manifest.json");
    await copyManifestFixture(fixturePublic, fixtureManifest);
    const manifest = JSON.parse(await readFile(fixtureManifest, "utf8"));
    const source = join(fixturePublic, ...manifestAssetPaths(manifest)[0].split("/"));
    await rm(source);
    await execFileAsync("/usr/bin/mkfifo", [source]);

    await expect(loadValidatedManifest({
      manifestPath: fixtureManifest,
      publicRoot: fixturePublic,
    })).rejects.toThrow("regular file");
  });

  it.each([
    ["legacy/v2/dance distribution", (copy) => {
      copy.motions.find(({ path }) => path.startsWith("motions-v2/"))
        .path = "motions/Acknowledging.vrma";
    }, "inventory distribution"],
    ["Idle Transition quarantine", (copy) => {
      copy.motions.find(({ id }) => id === "v2_idle_transition").availability = "enabled";
    }, "required curation"],
    ["Texting premise and availability", (copy) => {
      Object.assign(copy.motions.find(({ id }) => id === "v2_texting"), {
        availability: "enabled",
        premise: "none",
      });
    }, "required curation"],
    ["Listening To Music premise and availability", (copy) => {
      Object.assign(copy.motions.find(({ id }) => id === "v2_listening_to_music"), {
        availability: "enabled",
        premise: "none",
      });
    }, "required curation"],
    ["one-shot dances", (copy) => {
      copy.motions.find(({ role }) => role === "dance").loop = "repeat";
    }, "dance"],
    ["reduced-motion dance looping", (copy) => {
      copy.motions.find(({ role }) => role === "dance").reducedMotionSafe = true;
    }, "dance"],
    ["seven-motion dance curation", (copy) => {
      copy.motions.find(({ role }) => role === "dance").role = "gesture";
    }, "dance"],
  ])("rejects a manifest that changes %s", async (_label, mutate, error) => {
    const root = await temporaryDirectory("desktop-pet-character-curation-");
    const fixturePublic = join(root, "public");
    const fixtureManifest = join(root, "motion-manifest.json");
    const manifest = structuredClone(
      JSON.parse(await readFile(manifestPath, "utf8")),
    );
    mutate(manifest);
    await writeSmallManifestFixture(fixturePublic, fixtureManifest, manifest);

    await expect(loadValidatedManifest({
      manifestPath: fixtureManifest,
      publicRoot: fixturePublic,
    })).rejects.toThrow(error);
  });

  it("detects an extra destination file", async () => {
    const destinationRoot = join(
      await temporaryDirectory("desktop-pet-character-inventory-"),
      "destination",
    );
    const manifest = await loadValidatedManifest({ manifestPath, publicRoot });
    await copyManifestAssets({ manifest, publicRoot, destinationRoot });
    await writeFile(join(destinationRoot, ".DS_Store"), "incidental");

    await expect(verifyExactAssetInventory({
      manifest,
      publicRoot,
      destinationRoot,
    })).rejects.toThrow("Unexpected character asset inventory");
  });

  it("checks generated inventory freshness without writing", async () => {
    await expect(execFileAsync(process.execPath, [
      new URL("generate-character-assets.mjs", import.meta.url).pathname,
      "--check",
    ], { cwd: new URL("../", import.meta.url) })).resolves.toMatchObject({ stdout: "" });

    const fixtureRoot = await temporaryDirectory("desktop-pet-character-generator-");
    await mkdir(join(fixtureRoot, "scripts"));
    for (const relativePath of [
      "scripts/generated-character-assets.sh",
      "XcodeCharacterInputs.xcfilelist",
      "XcodeCharacterOutputs.xcfilelist",
    ]) {
      const source = new URL(relativePath, characterRoot);
      const destination = join(fixtureRoot, relativePath);
      await mkdir(dirname(destination), { recursive: true });
      await copyFile(source, destination);
    }
    await copyManifestFixture(
      join(fixtureRoot, "public"),
      join(fixtureRoot, "motion-manifest.json"),
    );
    const generatedShell = join(fixtureRoot, "scripts/generated-character-assets.sh");
    await writeFile(
      generatedShell,
      (await readFile(generatedShell, "utf8")).replace("catalog_files=(", "catalog_files=(\n  \"stale.vrma\""),
    );

    await expect(execFileAsync(process.execPath, [
      new URL("generate-character-assets.mjs", import.meta.url).pathname,
      "--check",
      "--root",
      fixtureRoot,
    ])).rejects.toMatchObject({
      stderr: expect.stringContaining("Generated character asset inventory is stale."),
    });
  });
});

function withPath(manifest, path) {
  const copy = structuredClone(manifest);
  copy.motions[0].path = path;
  return copy;
}

async function listFiles(root, prefix = "") {
  const result = [];
  for (const entry of await readdir(root, { withFileTypes: true })) {
    const relative = `${prefix}${entry.name}`;
    if (entry.isDirectory()) {
      result.push(...await listFiles(join(root, entry.name), `${relative}/`));
    } else {
      result.push(relative);
    }
  }
  return result.sort();
}

async function temporaryDirectory(prefix) {
  const directory = await mkdtemp(join(tmpdir(), prefix));
  temporaryDirectories.push(directory);
  return directory;
}

async function copyManifestFixture(fixturePublic, fixtureManifest) {
  const manifest = JSON.parse(await readFile(manifestPath, "utf8"));
  await writeSmallManifestFixture(fixturePublic, fixtureManifest, manifest);
}

async function writeSmallManifestFixture(fixturePublic, fixtureManifest, manifest) {
  await writeFile(fixtureManifest, `${JSON.stringify(manifest)}\n`);
  for (const relativePath of [
    ...manifest.avatars.map(({ path }) => path),
    ...manifest.motions.map(({ path }) => path),
  ]) {
    const destination = join(fixturePublic, ...relativePath.split("/"));
    await mkdir(dirname(destination), { recursive: true });
    await writeFile(destination, `fixture:${relativePath}`);
  }
}
