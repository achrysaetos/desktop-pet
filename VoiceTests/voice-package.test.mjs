import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  cpSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  rmSync,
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
    const root = mkdtempSync(path.join(tmpdir(), "voice-package-"));
    try {
      const copiedResources = path.join(root, "VoiceResources");
      cpSync(path.join(repositoryRoot, "VoiceResources"), copiedResources, {
        recursive: true,
      });
      const extraURL = path.join(copiedResources, "Voice", extraName);
      if (extraName.includes(".")) {
        writeFileSync(extraURL, "unexpected", "utf8");
      } else {
        mkdirSync(extraURL);
      }

      const check = spawnSync(
        process.execPath,
        [
          path.join(
            copiedResources,
            "scripts",
            "generate-voice-html.mjs",
          ),
          "--check",
        ],
        { cwd: root, encoding: "utf8" },
      );
      assert.notEqual(check.status, 0, `${extraName} must fail inventory.`);
    } finally {
      rmSync(root, { recursive: true, force: true });
    }
  }
});
