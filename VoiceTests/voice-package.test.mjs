import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  cpSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  renameSync,
  rmSync,
  symlinkSync,
  writeFileSync,
} from "node:fs";
import { tmpdir } from "node:os";
import { fileURLToPath } from "node:url";
import path from "node:path";
import test from "node:test";

const repositoryRoot = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "..",
);
const voiceDirectory = path.join(repositoryRoot, "VoiceResources", "Voice");
const generator = path.join(
  repositoryRoot,
  "VoiceResources",
  "scripts",
  "generate-voice-html.mjs",
);

function withCopiedResources(run) {
  const root = mkdtempSync(path.join(tmpdir(), "voice-package-"));
  try {
    const copiedResources = path.join(root, "VoiceResources");
    cpSync(path.join(repositoryRoot, "VoiceResources"), copiedResources, {
      recursive: true,
    });
    run({ copiedResources, root });
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
}

function runCopiedGenerator(copiedResources, mode) {
  return spawnSync(
    process.execPath,
    [
      path.join(copiedResources, "scripts", "generate-voice-html.mjs"),
      mode,
    ],
    { cwd: path.dirname(copiedResources), encoding: "utf8" },
  );
}

test("the committed Voice package is generated, fresh, and CSP hash pinned", () => {
  assert.deepEqual(
    readdirSync(voiceDirectory).sort(),
    ["voice-page.mjs", "voice-runtime.mjs", "voice.html"],
  );

  const check = spawnSync(process.execPath, [generator, "--check"], {
    cwd: repositoryRoot,
    encoding: "utf8",
  });
  assert.equal(
    check.status,
    0,
    check.stderr || check.stdout || "Voice package freshness check failed.",
  );

  const html = readFileSync(path.join(voiceDirectory, "voice.html"), "utf8");
  const scriptMatch = html.match(/<script type="module">([\s\S]*?)<\/script>/);
  assert.ok(scriptMatch, "voice.html must contain one inline module.");
  assert.equal((html.match(/<script\b/g) ?? []).length, 1);
  assert.doesNotMatch(html, /<script[^>]*\bsrc\s*=/);
  assert.doesNotMatch(scriptMatch[1], /^\s*(?:import|export)\s/m);

  const hashMatch = html.match(/script-src 'sha256-([^']+)'/);
  assert.ok(hashMatch, "The inline module must be authorized by one CSP hash.");
  const actualHash = createHash("sha256")
    .update(scriptMatch[1], "utf8")
    .digest("base64");
  assert.equal(hashMatch[1], actualHash);
  assert.doesNotMatch(html, /script-src[^;]*(?:'unsafe-inline'|'self')/);
});

test("the generator rejects extra Voice files and directories", () => {
  for (const extraName of ["extra.txt", "Unexpected"]) {
    withCopiedResources(({ copiedResources }) => {
      const extraURL = path.join(copiedResources, "Voice", extraName);
      if (extraName.includes(".")) {
        writeFileSync(extraURL, "unexpected", "utf8");
      } else {
        mkdirSync(extraURL);
      }

      const check = runCopiedGenerator(copiedResources, "--check");
      assert.notEqual(check.status, 0, `${extraName} must fail inventory.`);
    });
  }
});

test("the generator rejects a symlinked Voice directory without writing through it", () => {
  withCopiedResources(({ copiedResources, root }) => {
    const voiceURL = path.join(copiedResources, "Voice");
    const outsideVoiceURL = path.join(root, "outside-voice");
    renameSync(voiceURL, outsideVoiceURL);
    const outsideHTML = path.join(outsideVoiceURL, "voice.html");
    writeFileSync(outsideHTML, "outside-directory-marker", "utf8");
    symlinkSync(outsideVoiceURL, voiceURL, "dir");

    const write = runCopiedGenerator(copiedResources, "--write");

    assert.notEqual(write.status, 0, "A symlinked Voice directory must fail.");
    assert.equal(readFileSync(outsideHTML, "utf8"), "outside-directory-marker");
  });
});

test("the generator rejects symlinked module sources without following them", () => {
  for (const name of ["voice-runtime.mjs", "voice-page.mjs"]) {
    withCopiedResources(({ copiedResources, root }) => {
      const sourceURL = path.join(copiedResources, "Voice", name);
      const outsideURL = path.join(root, `outside-${name}`);
      renameSync(sourceURL, outsideURL);
      const outsideBefore = readFileSync(outsideURL, "utf8");
      symlinkSync(outsideURL, sourceURL, "file");

      const check = runCopiedGenerator(copiedResources, "--check");

      assert.notEqual(check.status, 0, `${name} symlink must fail.`);
      assert.equal(readFileSync(outsideURL, "utf8"), outsideBefore);
    });
  }
});

test("the generator rejects symlinked HTML without overwriting its target", () => {
  withCopiedResources(({ copiedResources, root }) => {
    const htmlURL = path.join(copiedResources, "Voice", "voice.html");
    const outsideURL = path.join(root, "outside-voice.html");
    writeFileSync(outsideURL, "outside-html-marker", "utf8");
    rmSync(htmlURL);
    symlinkSync(outsideURL, htmlURL, "file");

    const write = runCopiedGenerator(copiedResources, "--write");

    assert.notEqual(write.status, 0, "voice.html symlink must fail.");
    assert.equal(readFileSync(outsideURL, "utf8"), "outside-html-marker");
  });
});

test("the generator rejects every residual module-syntax token shape", () => {
  const mutations = [
    ["dynamic import", '\nimport("./unexpected.mjs");\n'],
    ["compact export", "\nexport{};\n"],
    ["star export", '\nexport*from"./unexpected.mjs";\n'],
    ["later-line export", "\nvoid 0; export {};\n"],
    ["comment-obscured export", "\nexport/*unexpected*/{};\n"],
    ["comment-obscured import", '\nimport/*unexpected*/("./unexpected.mjs");\n'],
  ];

  for (const [label, mutation] of mutations) {
    withCopiedResources(({ copiedResources }) => {
      const runtimeURL = path.join(
        copiedResources,
        "Voice",
        "voice-runtime.mjs",
      );
      writeFileSync(
        runtimeURL,
        readFileSync(runtimeURL, "utf8") + mutation,
        "utf8",
      );

      const write = runCopiedGenerator(copiedResources, "--write");

      assert.notEqual(write.status, 0, `${label} must be rejected.`);
    });
  }
});
