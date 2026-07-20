import { existsSync, lstatSync, readFileSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import path from "node:path";

const scriptDirectory = path.dirname(fileURLToPath(import.meta.url));
const characterDirectory = path.resolve(scriptDirectory, "..");
const manifestPath = path.join(characterDirectory, "asset-manifest.json");
const publicDirectory = path.join(characterDirectory, "public");
const outputPath = path.join(characterDirectory, "src", "catalog.generated.ts");
const idPattern = /^[a-z][a-z0-9_]*$/;
const pathPattern = /^[A-Za-z0-9 _./-]+$/;

function isObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function validateKeys(errors, record, keys, name) {
  if (!isObject(record)) {
    errors.push(`${name} must be an object`);
    return false;
  }

  for (const key of Object.keys(record)) {
    if (!keys.includes(key)) {
      errors.push(`${name} has unknown key "${key}"`);
    }
  }
  for (const key of keys) {
    if (!(key in record)) {
      errors.push(`${name} is missing key "${key}"`);
    }
  }
  return true;
}

function validateId(errors, value, name) {
  if (typeof value !== "string" || !idPattern.test(value)) {
    errors.push(`${name} must match ^[a-z][a-z0-9_]*$`);
  }
}

function validatePath(errors, value, name) {
  if (typeof value !== "string" || value.length === 0 || !pathPattern.test(value)) {
    errors.push(`${name} must be a relative ASCII asset path`);
    return;
  }
  if (value.startsWith("/")) {
    errors.push(`${name} must be relative`);
  }
  const segments = value.split("/");
  if (segments.some((segment) => segment.length === 0)) {
    errors.push(`${name} must not contain empty segments`);
  }
  if (segments.some((segment) => segment === "." || segment === "..")) {
    errors.push(`${name} must not contain . or .. segments`);
  }
}

function validateUnique(errors, records, key, kind) {
  const seen = new Set();
  records.forEach((record, index) => {
    const value = record?.[key];
    if (typeof value === "string" && seen.has(value)) {
      errors.push(`duplicate ${kind} ${key}: "${value}" at index ${index}`);
    }
    seen.add(value);
  });
}

export function validateManifest(manifest) {
  const errors = [];
  if (!isObject(manifest)) {
    return ["manifest must be an object"];
  }
  for (const key of Object.keys(manifest)) {
    if (!["avatars", "motions"].includes(key)) {
      errors.push(`manifest has unknown key "${key}"`);
    }
  }
  for (const key of ["avatars", "motions"]) {
    if (!Array.isArray(manifest[key])) {
      errors.push(`manifest.${key} must be an array`);
    }
  }
  if (errors.length > 0) return errors;

  manifest.avatars.forEach((avatar, index) => {
    const name = `avatars[${index}]`;
    if (!validateKeys(errors, avatar, ["id", "label", "path"], name)) return;
    validateId(errors, avatar.id, `${name}.id`);
    validatePath(errors, avatar.path, `${name}.path`);
    if (typeof avatar.label !== "string" || avatar.label.length === 0) {
      errors.push(`${name}.label must be a non-empty string`);
    }
  });
  manifest.motions.forEach((motion, index) => {
    const name = `motions[${index}]`;
    if (!validateKeys(errors, motion, ["id", "label", "path", "role", "loop", "availability"], name)) return;
    validateId(errors, motion.id, `${name}.id`);
    validatePath(errors, motion.path, `${name}.path`);
    if (typeof motion.label !== "string" || motion.label.length === 0) {
      errors.push(`${name}.label must be a non-empty string`);
    }
    if (!["persistent", "oneShot"].includes(motion.role)) {
      errors.push(`${name}.role must be "persistent" or "oneShot"`);
    }
    if (!["repeat", "once"].includes(motion.loop)) {
      errors.push(`${name}.loop must be "repeat" or "once"`);
    }
    if (motion.role === "persistent" && motion.loop !== "repeat") {
      errors.push(`${name} role "persistent" must use loop "repeat"`);
    }
    if (motion.role === "oneShot" && motion.loop !== "once") {
      errors.push(`${name} role "oneShot" must use loop "once"`);
    }
    if (!["production", "quarantined"].includes(motion.availability)) {
      errors.push(`${name}.availability must be "production" or "quarantined"`);
    }
    if (motion.role === "persistent" && motion.availability !== "production") {
      errors.push(`${name} persistent motions must be production`);
    }
  });
  validateUnique(errors, manifest.avatars, "id", "avatar");
  validateUnique(errors, manifest.avatars, "path", "avatar");
  validateUnique(errors, manifest.motions, "id", "motion");
  validateUnique(errors, manifest.motions, "path", "motion");

  const productionPersistentIds = manifest.motions
    .filter((motion) => motion?.availability === "production" && motion?.role === "persistent")
    .map((motion) => motion.id);
  if (JSON.stringify(productionPersistentIds) !== JSON.stringify(["standing_idle"])) {
    errors.push("production persistent motions must be exactly standing_idle");
  }
  return errors;
}

export function loadManifest({
  manifestPath: sourceManifestPath = manifestPath,
  publicDirectory: sourcePublicDirectory = publicDirectory,
} = {}) {
  const manifest = JSON.parse(readFileSync(sourceManifestPath, "utf8"));
  const errors = validateManifest(manifest);
  for (const [kind, records] of [["avatar", manifest.avatars], ["motion", manifest.motions]]) {
    if (!Array.isArray(records)) continue;
    records.forEach((record) => {
      if (typeof record?.path !== "string") return;
      const sourcePath = path.join(sourcePublicDirectory, record.path);
      if (!existsSync(sourcePath) || !lstatSync(sourcePath).isFile() || lstatSync(sourcePath).isSymbolicLink()) {
        errors.push(`${kind} source must be a regular nonsymlink file: ${record.path}`);
      }
    });
  }
  if (errors.length > 0) {
    throw new Error(`Invalid asset manifest:\n${errors.join("\n")}`);
  }
  return manifest;
}

function renderEntries(records, fields) {
  return records.map((record) => `  { ${fields.map((field) => `${field}: ${JSON.stringify(record[field])}`).join(", ")} },`).join("\n");
}

export function renderCatalog(manifest) {
  const productionMotions = manifest.motions.filter(({ availability }) => availability === "production");
  const quarantinedMotions = manifest.motions.filter(({ availability }) => availability === "quarantined");
  return `// This file is generated by scripts/sync-asset-manifest.mjs. Do not edit.\n\nexport const GENERATED_AVATARS = [\n${renderEntries(manifest.avatars, ["id", "label", "path"])}\n] as const;\n\nexport const GENERATED_MOTIONS = [\n${renderEntries(productionMotions, ["id", "label", "path", "role", "loop"])}\n] as const;\n\nexport const GENERATED_QUARANTINED_MOTIONS = [\n${renderEntries(quarantinedMotions, ["id", "label", "path", "role", "loop"])}\n] as const;\n`;
}

function main() {
  const arguments_ = process.argv.slice(2);
  const checkMode = arguments_.length === 1 && arguments_[0] === "--check";
  if (arguments_.length !== 0 && !checkMode) {
    throw new Error("Usage: node scripts/sync-asset-manifest.mjs [--check]");
  }

  const catalog = renderCatalog(loadManifest());
  if (checkMode) {
    if (!existsSync(outputPath) || readFileSync(outputPath, "utf8") !== catalog) {
      console.error("catalog.generated.ts is out of date; run npm run sync:assets");
      process.exitCode = 1;
    }
    return;
  }
  writeFileSync(outputPath, catalog);
}

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  main();
}
