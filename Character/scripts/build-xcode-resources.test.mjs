import { execFile } from "node:child_process";
import { mkdtemp, mkdir, readdir, readFile, rm, symlink, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { promisify } from "node:util";

import { afterEach, describe, expect, it } from "vitest";

const execFileAsync = promisify(execFile);
const fixtureRoots = [];
const expectedMotions = [
  "motions-v2/Breathing Idle.vrma",
  "motions-v2/Acknowledging.vrma",
  "motions-v2/Fist Pump.vrma",
  "motions-v2/Hand Raising.vrma",
  "motions-v2/Thinking.vrma",
  "motions-v2/Thoughtful Head Shake.vrma",
  "motions-v2/Weight Shift.vrma",
];
const expectedFiles = [
  "assets/character.js",
  "assets/production.css",
  "models/female.vrm",
  "models/male.vrm",
  ...expectedMotions,
  "production.html",
];

afterEach(async () => {
  await Promise.all(fixtureRoots.splice(0).map((root) =>
    rm(root, { force: true, recursive: true })
  ));
});

describe("Xcode character resource staging", () => {
  it("replaces stale regular, symlink, and special entries with the exact bundle", async () => {
    const fixture = await createFixture();
    await writeFile(join(fixture.destination, "stale.txt"), "stale");
    await symlink("production.html", join(fixture.destination, "incidental-link"));
    await execFileAsync("/usr/bin/mkfifo", [join(fixture.destination, "incidental-fifo")]);

    await execFileAsync("/bin/bash", [fixture.builder, fixture.destination]);

    expect(await listEntries(fixture.destination)).toEqual([
      "assets/",
      "assets/character.js",
      "assets/production.css",
      "models/",
      "models/female.vrm",
      "models/male.vrm",
      "motions-v2/",
      "motions-v2/Acknowledging.vrma",
      "motions-v2/Breathing Idle.vrma",
      "motions-v2/Fist Pump.vrma",
      "motions-v2/Hand Raising.vrma",
      "motions-v2/Thinking.vrma",
      "motions-v2/Thoughtful Head Shake.vrma",
      "motions-v2/Weight Shift.vrma",
      "production.html",
    ]);
  });

  it("rejects a required source that is a symlink", async () => {
    const fixture = await createFixture();
    const source = join(fixture.character, "Embedded/production.html");
    const external = join(fixture.root, "external.html");
    await writeFile(external, "external");
    await rm(source);
    await symlink(external, source);

    await expect(
      execFileAsync("/bin/bash", [fixture.builder, fixture.destination]),
    ).rejects.toMatchObject({ stderr: expect.stringContaining("production.html") });
  });

  it("rejects the source Character directory without deleting it", async () => {
    const fixture = await createFixture();
    const marker = join(fixture.character, "source-marker.txt");
    await writeFile(marker, "preserve");

    await expect(
      execFileAsync("/bin/bash", [fixture.builder, fixture.character]),
    ).rejects.toMatchObject({ stderr: expect.stringContaining("Refusing unsafe") });

    expect(await readFile(marker, "utf8")).toBe("preserve");
    expect(await readFile(fixture.builder, "utf8")).toContain("set -euo pipefail");
  });

  it("rejects a source alias through a symlinked destination ancestor", async () => {
    const fixture = await createFixture();
    const aliasContents = join(fixture.root, "Alias/Contents");
    await mkdir(aliasContents, { recursive: true });
    await symlink(fixture.root, join(aliasContents, "Resources"));
    const aliasedSource = join(aliasContents, "Resources/Character");
    const marker = join(fixture.character, "source-marker.txt");
    await writeFile(marker, "preserve");

    await expect(
      execFileAsync("/bin/bash", [fixture.builder, aliasedSource]),
    ).rejects.toMatchObject({ stderr: expect.stringContaining("source Character") });

    expect(await readFile(marker, "utf8")).toBe("preserve");
  });
});

async function createFixture() {
  const root = await mkdtemp(join(tmpdir(), "desktop-pet-xcode-staging-test-"));
  fixtureRoots.push(root);
  const character = join(root, "Character");
  const builder = join(character, "scripts/build-xcode-resources.sh");
  const destination = join(root, "Build/Contents/Resources/Character");
  await mkdir(dirname(builder), { recursive: true });
  await mkdir(destination, { recursive: true });
  await writeFile(
    builder,
    await readFile(new URL("build-xcode-resources.sh", import.meta.url)),
  );
  await writeFile(
    join(character, "production-motion-assets.txt"),
    `${expectedMotions.join("\n")}\n`,
  );
  for (const relativePath of expectedFiles) {
    const sourceRoot = relativePath.startsWith("assets/") || relativePath === "production.html"
      ? join(character, "Embedded")
      : join(character, "public");
    const source = join(sourceRoot, relativePath);
    await mkdir(dirname(source), { recursive: true });
    await writeFile(source, `fixture:${relativePath}`);
  }
  return { builder, character, destination, root };
}

async function listEntries(root) {
  const entries = [];
  async function visit(directory, prefix = "") {
    for (const entry of await readdir(directory, { withFileTypes: true })) {
      const relativePath = `${prefix}${entry.name}`;
      if (entry.isDirectory()) {
        entries.push(`${relativePath}/`);
        await visit(join(directory, entry.name), `${relativePath}/`);
      } else {
        entries.push(relativePath);
      }
    }
  }
  await visit(root);
  return entries.sort();
}
