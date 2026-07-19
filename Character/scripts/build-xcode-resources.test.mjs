import { execFile } from "node:child_process";
import {
  mkdtemp,
  mkdir,
  readdir,
  readFile,
  realpath,
  rename,
  rm,
  symlink,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { promisify } from "node:util";

import { afterEach, describe, expect, it } from "vitest";

const execFileAsync = promisify(execFile);
const fixtureRoots = [];
const embeddedFiles = [
  "assets/character.js",
  "assets/production.css",
  "production.html",
];
const manifest = JSON.parse(
  await readFile(new URL("../motion-manifest.json", import.meta.url), "utf8"),
);
const catalogFiles = [
  ...manifest.avatars.map(({ path }) => path),
  ...manifest.motions.map(({ path }) => path),
].sort();
const expectedFiles = [...embeddedFiles, ...catalogFiles].sort();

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

    expect(await listFiles(fixture.destination)).toEqual(expectedFiles);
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

  it("rejects a symlinked intermediate catalog source directory", async () => {
    const fixture = await createFixture();
    const sourceDirectory = join(fixture.character, "public/motions-v2");
    const externalDirectory = join(fixture.root, "external-motions-v2");
    await rename(sourceDirectory, externalDirectory);
    await symlink(externalDirectory, sourceDirectory);

    await expect(
      execFileAsync("/bin/bash", [fixture.builder, fixture.destination]),
    ).rejects.toMatchObject({
      stderr: expect.stringContaining("Unsafe Character source directory"),
    });
  });

  it("rejects a symlinked destination ancestor without deleting the escaped tree", async () => {
    const fixture = await createFixture();
    const destinationParent = dirname(fixture.destination);
    const escapedParent = join(fixture.root, "escaped-resources");
    const escapedCharacter = join(escapedParent, "Character");
    const sentinel = join(escapedCharacter, "sentinel.txt");
    await mkdir(escapedCharacter, { recursive: true });
    await writeFile(sentinel, "must survive");
    await rm(destinationParent, { recursive: true });
    await symlink(escapedParent, destinationParent);

    await expect(
      execFileAsync("/bin/bash", [fixture.builder, fixture.destination]),
    ).rejects.toMatchObject({
      stderr: expect.stringContaining("Unsafe Character destination directory"),
    });
    await expect(readFile(sentinel, "utf8")).resolves.toBe("must survive");
  });
});

async function createFixture() {
  const temporaryRoot = await mkdtemp(join(tmpdir(), "desktop-pet-xcode-staging-test-"));
  const root = await realpath(temporaryRoot);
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
    join(dirname(builder), "generated-character-assets.sh"),
    await readFile(new URL("generated-character-assets.sh", import.meta.url)),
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

async function listFiles(root) {
  const entries = [];
  async function visit(directory, prefix = "") {
    for (const entry of await readdir(directory, { withFileTypes: true })) {
      const relativePath = `${prefix}${entry.name}`;
      if (entry.isDirectory()) {
        await visit(join(directory, entry.name), `${relativePath}/`);
      } else {
        entries.push(relativePath);
      }
    }
  }
  await visit(root);
  return entries.sort();
}
