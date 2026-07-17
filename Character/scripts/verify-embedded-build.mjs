import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { join, resolve } from "node:path";

import {
  listCharacterBuildFiles,
  validateCharacterWebFiles,
} from "./verify-production-build.mjs";

const EXPECTED_FILES = [
  "assets/character.js",
  "assets/production.css",
  "production.html",
];
const REQUIRED_CSP_DIRECTIVES = [
  "default-src 'none'",
  "script-src 'self'",
  "style-src 'self'",
  "connect-src 'self' desktop-pet-asset:",
  "img-src 'self' blob: data:",
  "font-src 'none'",
  "media-src 'none'",
  "object-src 'none'",
  "frame-src 'none'",
  "worker-src 'none'",
  "base-uri 'none'",
  "form-action 'none'",
];

export async function verifyEmbeddedBuild(outputDirectory, referenceDirectory) {
  const output = resolve(outputDirectory);
  const files = await listCharacterBuildFiles(output);
  const errors = [];

  compareInventory("embedded output", files, errors);
  await validateCharacterWebFiles(output, files, errors);
  if (files.includes("production.html")) {
    const html = await readFile(join(output, "production.html"), "utf8");
    validateCSPMeta(html, errors);
  }

  if (referenceDirectory !== undefined) {
    const reference = resolve(referenceDirectory);
    const referenceFiles = await listCharacterBuildFiles(reference);
    compareInventory("embedded reference", referenceFiles, errors);
    if (samePaths(files, referenceFiles)) {
      for (const path of EXPECTED_FILES) {
        const outputBytes = await readFile(join(output, ...path.split("/")));
        const referenceBytes = await readFile(join(reference, ...path.split("/")));
        if (!outputBytes.equals(referenceBytes)) {
          errors.push(`${path}: does not match reference`);
        }
      }
    }
  }

  if (errors.length > 0) {
    throw new Error(
      `Embedded character bundle verification failed:\n${errors.sort().join("\n")}`,
    );
  }
  return { files: files.length };
}

function compareInventory(label, actual, errors) {
  if (!samePaths(actual, EXPECTED_FILES)) {
    errors.push(`${label}: expected exactly ${EXPECTED_FILES.join(", ")}`);
  }
}

function samePaths(left, right) {
  return JSON.stringify([...left].sort()) === JSON.stringify([...right].sort());
}

function validateCSPMeta(html, errors) {
  const activeHtml = html.replace(/<!--[\s\S]*?-->/g, "");
  const policies = [];
  for (const match of activeHtml.matchAll(/<meta\b[^>]*>/gi)) {
    const attributes = parseAttributes(match[0]);
    if (attributes === null) {
      errors.push("production.html: CSP meta contains duplicate attributes");
      continue;
    }
    if (attributes.get("http-equiv")?.trim().toLowerCase() === "content-security-policy") {
      policies.push(attributes.get("content"));
    }
  }

  if (policies.length !== 1 || policies[0] === undefined) {
    errors.push("production.html: expected exactly one active CSP meta policy");
    return;
  }

  const actual = normalizePolicy(policies[0]);
  const expected = [...REQUIRED_CSP_DIRECTIVES].sort();
  if (actual === null || JSON.stringify(actual) !== JSON.stringify(expected)) {
    errors.push("production.html: active CSP policy does not match the required directives");
  }
}

function parseAttributes(tag) {
  const attributes = new Map();
  const pattern = /\b([^\s=/>]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))/g;
  for (const match of tag.matchAll(pattern)) {
    const name = match[1].toLowerCase();
    if (attributes.has(name)) {
      return null;
    }
    attributes.set(name, match[2] ?? match[3] ?? match[4]);
  }
  return attributes;
}

function normalizePolicy(policy) {
  const directives = [];
  const names = new Set();
  for (const rawDirective of policy.split(";")) {
    const normalized = rawDirective.trim().replace(/\s+/g, " ");
    if (normalized.length === 0) {
      continue;
    }
    const separator = normalized.indexOf(" ");
    const name = (
      separator === -1 ? normalized : normalized.slice(0, separator)
    ).toLowerCase();
    if (names.has(name)) {
      return null;
    }
    names.add(name);
    directives.push(separator === -1 ? name : `${name}${normalized.slice(separator)}`);
  }
  return directives.sort();
}

const invokedPath = process.argv[1] === undefined ? "" : resolve(process.argv[1]);
if (invokedPath === fileURLToPath(import.meta.url)) {
  const output = process.argv[2] ?? "Embedded";
  try {
    const result = await verifyEmbeddedBuild(output);
    console.log(`Verified embedded character bundle: ${result.files} files.`);
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
