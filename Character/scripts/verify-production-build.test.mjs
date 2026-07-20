import { cp, mkdtemp, mkdir, readFile, rename, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { afterEach, describe, expect, it } from "vitest";

import { verifyProductionBuild } from "./verify-production-build.mjs";

const temporaryDirectories = [];
const expectedAssets = [
  "models/female.vrm",
  "models/male.vrm",
  "motions-v2/Breathing Idle.vrma",
  "motions-v2/Acknowledging.vrma",
  "motions-v2/Fist Pump.vrma",
  "motions-v2/Hand Raising.vrma",
  "motions-v2/Thinking.vrma",
  "motions-v2/Thoughtful Head Shake.vrma",
  "motions-v2/Weight Shift.vrma",
];
const validPolicy = [
  "default-src 'none'",
  "script-src 'self'",
  "style-src 'self'",
  "connect-src 'self' blob: desktop-pet-asset:",
  "img-src 'self' blob: data:",
  "font-src 'none'",
  "media-src 'none'",
  "object-src 'none'",
  "frame-src 'none'",
  "worker-src 'none'",
  "base-uri 'none'",
  "form-action 'none'",
].join("; ");

afterEach(async () => {
  await Promise.all(temporaryDirectories.splice(0).map((path) =>
    rm(path, { force: true, recursive: true })
  ));
});

describe("production bundle verifier", () => {
  it("rejects a canonical non-production motion path embedded in executable JavaScript", async () => {
    const fixture = await createFixture();
    const manifest = JSON.parse(
      await readFile(new URL("../motion-manifest.json", import.meta.url), "utf8"),
    );
    const nonProduction = manifest.motions.find(({ availability }) =>
      availability === "auditionOnly" || availability === "quarantined"
    );
    await writeFile(
      join(fixture.output, "assets/character-fixture.js"),
      `globalThis.motionPath=${JSON.stringify(nonProduction.path)};`,
    );

    await expect(
      verifyProductionBuild(fixture.output, fixture.publicRoot),
    ).rejects.toThrow(`embeds non-production motion: ${nonProduction.path}`);
  });

  it("accepts exactly the hashed catalog assets and relative production URLs", async () => {
    const fixture = await createFixture();

    const result = await verifyProductionBuild(fixture.output, fixture.publicRoot);

    expect(result.models).toBe(2);
    expect(result.motions).toBe(7);
    expect(result.files).toBe(12);
  });

  it("accepts the stable executable names used by the packaged app", async () => {
    const fixture = await createFixture();
    await rename(
      join(fixture.output, "assets/character-fixture.js"),
      join(fixture.output, "assets/character.js"),
    );
    await rename(
      join(fixture.output, "assets/production-fixture.css"),
      join(fixture.output, "assets/production.css"),
    );
    await writeFile(
      join(fixture.output, "production.html"),
      withPolicy('<link rel="stylesheet" href="./assets/production.css"><script defer src="./assets/character.js"></script>'),
    );

    const result = await verifyProductionBuild(fixture.output, fixture.publicRoot);

    expect(result).toEqual({ files: 12, models: 2, motions: 7 });
  });

  it.each([
    ["missing texture blob permission", validPolicy.replace(
      "connect-src 'self' blob: desktop-pet-asset:",
      "connect-src 'self' desktop-pet-asset:",
    )],
    ["widened connection policy", validPolicy.replace(
      "connect-src 'self' blob: desktop-pet-asset:",
      "connect-src 'self' blob: desktop-pet-asset: https:",
    )],
  ])("rejects a %s", async (_label, policy) => {
    const fixture = await createFixture();
    await writeFile(
      join(fixture.output, "production.html"),
      `<meta http-equiv="Content-Security-Policy" content="${policy}"><link rel="stylesheet" href="./assets/production-fixture.css"><script defer src="./assets/character-fixture.js"></script>`,
    );

    await expect(
      verifyProductionBuild(fixture.output, fixture.publicRoot),
    ).rejects.toThrow("CSP");
  });

  it.each([
    ["module entry", '<link rel="stylesheet" href="./assets/production-fixture.css"><script type="module" src="./assets/character-fixture.js"></script>'],
    ["script crossorigin", '<link rel="stylesheet" href="./assets/production-fixture.css"><script defer crossorigin src="./assets/character-fixture.js"></script>'],
    ["stylesheet crossorigin", '<link rel="stylesheet" crossorigin href="./assets/production-fixture.css"><script defer src="./assets/character-fixture.js"></script>'],
    ["non-deferred entry", '<link rel="stylesheet" href="./assets/production-fixture.css"><script src="./assets/character-fixture.js"></script>'],
    ["missing entry", '<link rel="stylesheet" href="./assets/production-fixture.css">'],
    ["duplicate entry", '<link rel="stylesheet" href="./assets/production-fixture.css"><script defer src="./assets/character-fixture.js"></script><script defer src="./assets/character-fixture.js"></script>'],
    ["inline entry", '<link rel="stylesheet" href="./assets/production-fixture.css"><script defer>globalThis.desktopPetCharacter={}</script>'],
  ])("rejects a %s in production HTML", async (_label, html) => {
    const fixture = await createFixture();
    await writeFile(join(fixture.output, "production.html"), html);

    await expect(
      verifyProductionBuild(fixture.output, fixture.publicRoot),
    ).rejects.toThrow("file-compatible");
  });

  it.each([
    ["source map", async (fixture) => writeFile(join(fixture.output, "assets/app.js.map"), "{}")],
    ["Finder metadata", async (fixture) => writeFile(join(fixture.output, ".DS_Store"), "metadata")],
    ["development HTML", async (fixture) => writeFile(join(fixture.output, "index.html"), "<div id=controls></div>")],
    ["TypeScript", async (fixture) => writeFile(join(fixture.output, "assets/source.ts"), "export {}")],
    ["test", async (fixture) => writeFile(join(fixture.output, "assets/app.test.js"), "")],
    ["absolute URL", async (fixture) => writeFile(join(fixture.output, "production.html"), '<script src="/assets/app.js"></script>')],
    ["audition-only motion", async (fixture) => copyForbiddenMotion(
      fixture,
      "dances/Dance A.vrma",
    )],
    ["quarantined motion", async (fixture) => copyForbiddenMotion(
      fixture,
      "motions/standing_idle.vrma",
    )],
  ])("rejects a %s", async (_label, mutate) => {
    const fixture = await createFixture();
    await mutate(fixture);

    await expect(
      verifyProductionBuild(fixture.output, fixture.publicRoot),
    ).rejects.toThrow();
  });

  it("rejects a remote URL in an otherwise allowed executable", async () => {
    const fixture = await createFixture();
    await writeFile(
      join(fixture.output, "assets/character-fixture.js"),
      'fetch("https://example.com")',
    );

    await expect(
      verifyProductionBuild(fixture.output, fixture.publicRoot),
    ).rejects.toThrow("remote or localhost URL is forbidden");
  });

  it.each([
    ["hex-escaped scheme", 'fetch("https\\x3a//example.com")'],
    ["unicode-escaped scheme", 'fetch("https\\u003a//example.com")'],
    ["escaped localhost", 'const host="local\\x68ost"'],
    [
      "known license URL used as a network target",
      'fetch("https://vrm.dev/licenses/1.0/")',
    ],
  ])("rejects a %s in an allowed executable", async (_label, source) => {
    const fixture = await createFixture();
    await writeFile(
      join(fixture.output, "assets/character-fixture.js"),
      source,
    );

    await expect(
      verifyProductionBuild(fixture.output, fixture.publicRoot),
    ).rejects.toThrow("remote or localhost URL is forbidden");
  });

  it("rejects a catalog asset whose hash differs from public", async () => {
    const fixture = await createFixture();
    await writeFile(join(fixture.output, "models/female.vrm"), "tampered");

    await expect(
      verifyProductionBuild(fixture.output, fixture.publicRoot),
    ).rejects.toThrow("hash");
  });

  it("rejects a file outside the exact production inventory", async () => {
    const fixture = await createFixture();
    await writeFile(join(fixture.output, "unexpected.wasm"), "payload");

    await expect(
      verifyProductionBuild(fixture.output, fixture.publicRoot),
    ).rejects.toThrow("unexpected file");
  });
});

async function createFixture() {
  const root = await mkdtemp(join(tmpdir(), "desktop-pet-character-verifier-"));
  temporaryDirectories.push(root);
  const output = join(root, "output");
  const publicRoot = join(root, "public");
  await mkdir(join(output, "assets"), { recursive: true });
  await mkdir(publicRoot, { recursive: true });
  const repositoryPublic = new URL("../public/", import.meta.url);
  for (const relativePath of expectedAssets) {
    await mkdir(join(publicRoot, dirname(relativePath)), { recursive: true });
    await mkdir(join(output, dirname(relativePath)), { recursive: true });
    await cp(new URL(relativePath, repositoryPublic), join(publicRoot, relativePath));
    await cp(new URL(relativePath, repositoryPublic), join(output, relativePath));
  }
  await writeFile(
    join(output, "production.html"),
    withPolicy('<link rel="stylesheet" href="./assets/production-fixture.css"><script defer src="./assets/character-fixture.js"></script>'),
  );
  await writeFile(
    join(output, "assets/production-fixture.css"),
    "body{background:url(../models/female.vrm)}",
  );
  await writeFile(join(output, "assets/character-fixture.js"), "globalThis.character=true;");
  return { output, publicRoot };
}

function withPolicy(html) {
  return `<meta http-equiv="Content-Security-Policy" content="${validPolicy}">${html}`;
}

async function copyForbiddenMotion(fixture, relativePath) {
  const destination = join(fixture.output, relativePath);
  await mkdir(dirname(destination), { recursive: true });
  await cp(new URL(`../public/${relativePath}`, import.meta.url), destination);
}
