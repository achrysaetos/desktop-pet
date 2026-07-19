import { COPYFILE_EXCL } from "node:constants";
import { copyFile, lstat, mkdir, readFile, readdir, realpath } from "node:fs/promises";
import { dirname, isAbsolute, relative, resolve, sep } from "node:path";

const ROOT_KEYS = ["avatars", "defaultIdleMotionId", "motions"];
const AVATAR_KEYS = ["id", "label", "path"];
const MOTION_KEYS = [
  "id",
  "label",
  "path",
  "family",
  "role",
  "loop",
  "energy",
  "intensity",
  "fadeInMilliseconds",
  "fadeOutMilliseconds",
  "transitionClass",
  "rootPolicy",
  "cooldownFamily",
  "reducedMotionSafe",
  "preload",
  "availability",
  "premise",
];
const AVATAR_IDS = ["female", "male"];
const FAMILIES = [
  "idle",
  "speak",
  "acknowledge",
  "recover",
  "dance",
  "celebrate",
  "attention",
  "social",
  "cognitive",
  "survey",
  "self-adjust",
  "play",
];
const ROLES = ["idle", "gesture", "dance"];
const LOOPS = ["repeat", "once"];
const TRANSITION_CLASSES = ["neutral", "expansive"];
const ROOT_POLICIES = ["inPlace"];
const PRELOADS = ["bootstrap", "lazy"];
const AVAILABILITIES = ["enabled", "explicitOnly", "quarantined"];
const PREMISES = ["none", "phone", "music"];
const MOTION_ID = /^[a-z][a-z0-9_]*$/;
const MOTION_PATH = /^(?:motions|motions-v2|dances)\/[^/]+\.vrma$/;
const AVATAR_PATH = /^models\/[a-z]+\.vrm$/;
const MAX_FADE_MILLISECONDS = 5_000;

export async function loadValidatedManifest({ manifestPath, publicRoot }) {
  const manifestFile = resolvePath(manifestPath);
  const manifestStat = await lstat(manifestFile);
  if (manifestStat.isSymbolicLink() || !manifestStat.isFile()) {
    throw new Error(`Motion manifest is not a regular file: ${manifestFile}`);
  }

  let value;
  try {
    value = JSON.parse(await readFile(manifestFile, "utf8"));
  } catch (error) {
    throw new Error(`Unable to parse motion manifest: ${manifestFile}`, { cause: error });
  }
  const manifest = parseManifest(value);
  await validateAssetSources(manifest, publicRoot);
  return manifest;
}

export function manifestAssetPaths(manifest) {
  if (!isRecord(manifest) || !Array.isArray(manifest.avatars) || !Array.isArray(manifest.motions)) {
    throw new Error("Invalid motion manifest asset inventory");
  }
  const paths = [
    ...manifest.avatars.map(({ path }) => validateAssetPath(path)),
    ...manifest.motions.map(({ path }) => validateAssetPath(path)),
  ].sort();
  if (new Set(paths).size !== paths.length) {
    throw new Error("Motion manifest contains duplicate asset paths");
  }
  return paths;
}

export async function copyManifestAssets({ manifest, publicRoot, destinationRoot }) {
  const paths = manifestAssetPaths(manifest);
  const sourceRoot = await validateDirectoryRoot(publicRoot, "public root");
  const destinationPath = resolvePath(destinationRoot);

  await preflightSources(paths, sourceRoot);
  const destination = await ensureDestinationRoot(destinationPath);
  for (const relativePath of paths) {
    const target = resolveBeneath(destination, relativePath, "unsafe asset path");
    await ensureSafeDestinationDirectory(destination, dirname(target));
    await copyFile(
      resolveBeneath(sourceRoot, relativePath, "unsafe asset path"),
      target,
      COPYFILE_EXCL,
    );
    await assertRegularFile(target, `Copied character asset is not a regular file: ${relativePath}`);
    await compareFiles(
      resolveBeneath(sourceRoot, relativePath, "unsafe asset path"),
      target,
      `Character asset copy mismatch: ${relativePath}`,
    );
  }
}

export async function verifyExactAssetInventory({ manifest, publicRoot, destinationRoot }) {
  const paths = manifestAssetPaths(manifest);
  const sourceRoot = await validateDirectoryRoot(publicRoot, "public root");
  const destination = await validateDirectoryRoot(destinationRoot, "destination root");
  await preflightSources(paths, sourceRoot);

  const expectedEntries = [
    ...assetDirectories(paths).map((path) => `${path}/`),
    ...paths,
  ].sort();
  const actualEntries = await listInventory(destination);
  if (JSON.stringify(actualEntries) !== JSON.stringify(expectedEntries)) {
    throw new Error("Unexpected character asset inventory.");
  }

  for (const relativePath of paths) {
    const source = resolveBeneath(sourceRoot, relativePath, "unsafe asset path");
    const target = resolveBeneath(destination, relativePath, "unsafe asset path");
    await assertRegularFile(target, `Invalid copied character asset: ${relativePath}`);
    await compareFiles(source, target, `Character asset copy mismatch: ${relativePath}`);
  }
}

export function renderShellInventory(manifest) {
  const paths = manifestAssetPaths(manifest);
  return [
    "catalog_directories=(",
    ...assetDirectories(paths).map((path) => `  ${shellQuote(path)}`),
    ")",
    "catalog_files=(",
    ...paths.map((path) => `  ${shellQuote(path)}`),
    ")",
    "",
  ].join("\n");
}

export function renderXcodeInputs(manifest) {
  return [
    "$(SRCROOT)/Character/scripts/build-xcode-resources.sh",
    "$(SRCROOT)/Character/scripts/generated-character-assets.sh",
    "$(SRCROOT)/Character/Embedded/production.html",
    "$(SRCROOT)/Character/Embedded/assets/character.js",
    "$(SRCROOT)/Character/Embedded/assets/production.css",
    ...manifestAssetPaths(manifest).map((path) => `$(SRCROOT)/Character/public/${path}`),
    "",
  ].join("\n");
}

export function renderXcodeOutputs(manifest) {
  const prefix = "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character";
  const paths = manifestAssetPaths(manifest);
  return [
    prefix,
    `${prefix}/assets`,
    ...assetDirectories(paths).map((path) => `${prefix}/${path}`),
    `${prefix}/production.html`,
    `${prefix}/assets/character.js`,
    `${prefix}/assets/production.css`,
    ...paths.map((path) => `${prefix}/${path}`),
    "",
  ].join("\n");
}

function parseManifest(value) {
  if (!hasExactKeys(value, ROOT_KEYS) || !Array.isArray(value.avatars) || !Array.isArray(value.motions)) {
    throw new Error("Motion manifest must have exact root keys and array entries");
  }
  const avatars = value.avatars.map(parseAvatar);
  const motions = value.motions.map(parseMotion);
  if (
    avatars.length !== 2 ||
    avatars.some((avatar, index) => avatar.id !== AVATAR_IDS[index]) ||
    new Set(avatars.map(({ path }) => path)).size !== avatars.length
  ) {
    throw new Error("Motion manifest must define female and male avatars exactly once");
  }
  if (
    motions.length !== 52 ||
    new Set(motions.map(({ id }) => id)).size !== motions.length ||
    new Set(motions.map(({ path }) => path)).size !== motions.length
  ) {
    throw new Error("Motion manifest must define 52 unique motions and paths");
  }
  const inventoryCounts = {
    legacy: motions.filter(({ path }) => path.startsWith("motions/")).length,
    motionsV2: motions.filter(({ path }) => path.startsWith("motions-v2/")).length,
    dances: motions.filter(({ path }) => path.startsWith("dances/")).length,
  };
  if (
    inventoryCounts.legacy !== 6 ||
    inventoryCounts.motionsV2 !== 41 ||
    inventoryCounts.dances !== 5
  ) {
    throw new Error("Motion manifest must preserve the 6/41/5 inventory distribution");
  }
  const idleTransition = motions.find(({ id }) => id === "v2_idle_transition");
  const texting = motions.find(({ id }) => id === "v2_texting");
  const listeningToMusic = motions.find(({ id }) => id === "v2_listening_to_music");
  if (
    idleTransition?.availability !== "quarantined" ||
    texting?.availability !== "explicitOnly" || texting.premise !== "phone" ||
    listeningToMusic?.availability !== "explicitOnly" ||
    listeningToMusic.premise !== "music"
  ) {
    throw new Error("Motion manifest does not preserve the required curation");
  }
  const dances = motions.filter(({ role }) => role === "dance");
  if (
    dances.length !== 7 ||
    dances.some(({ loop, reducedMotionSafe }) => loop !== "once" || reducedMotionSafe)
  ) {
    throw new Error("Motion manifest must preserve seven one-shot, non-hard-loop dances");
  }
  if (!motions.some(({ preload, role }) => preload === "bootstrap" && role === "idle")) {
    throw new Error("Motion manifest must define a bootstrap idle motion");
  }
  const defaultMotion = motions.find(({ id }) => id === value.defaultIdleMotionId);
  if (typeof value.defaultIdleMotionId !== "string" || defaultMotion?.role !== "idle") {
    throw new Error("Motion manifest default idle must name an idle motion");
  }
  return Object.freeze({
    avatars: Object.freeze(avatars),
    defaultIdleMotionId: value.defaultIdleMotionId,
    motions: Object.freeze(motions),
  });
}

function parseAvatar(value) {
  if (
    !hasExactKeys(value, AVATAR_KEYS) ||
    !AVATAR_IDS.includes(value.id) ||
    !isNonEmptyString(value.label) ||
    typeof value.path !== "string" ||
    !AVATAR_PATH.test(value.path)
  ) {
    throw new Error("Invalid avatar definition");
  }
  validateAssetPath(value.path);
  return Object.freeze({ id: value.id, label: value.label, path: value.path });
}

function parseMotion(value) {
  if (
    !hasExactKeys(value, MOTION_KEYS) ||
    typeof value.id !== "string" || !MOTION_ID.test(value.id) ||
    !isNonEmptyString(value.label) ||
    typeof value.path !== "string" || !MOTION_PATH.test(value.path) ||
    !FAMILIES.includes(value.family) ||
    !ROLES.includes(value.role) ||
    !LOOPS.includes(value.loop) ||
    !isUnitInterval(value.energy) ||
    !isUnitInterval(value.intensity) ||
    !isFadeMilliseconds(value.fadeInMilliseconds) ||
    !isFadeMilliseconds(value.fadeOutMilliseconds) ||
    !TRANSITION_CLASSES.includes(value.transitionClass) ||
    !ROOT_POLICIES.includes(value.rootPolicy) ||
    !FAMILIES.includes(value.cooldownFamily) ||
    typeof value.reducedMotionSafe !== "boolean" ||
    !PRELOADS.includes(value.preload) ||
    !AVAILABILITIES.includes(value.availability) ||
    !PREMISES.includes(value.premise)
  ) {
    throw new Error("Invalid motion definition");
  }
  if (value.role === "dance" && (value.loop !== "once" || value.reducedMotionSafe)) {
    throw new Error("Invalid dance curation: dances must be one-shot and never hard-loop");
  }
  if (
    (value.role === "idle" && value.loop !== "repeat") ||
    (value.role !== "idle" && value.loop !== "once") ||
    (value.preload === "bootstrap" &&
      (value.availability !== "enabled" || value.premise !== "none"))
  ) {
    throw new Error("Incompatible motion metadata");
  }
  validateAssetPath(value.path);
  return Object.freeze(Object.fromEntries(MOTION_KEYS.map((key) => [key, value[key]])));
}

async function validateAssetSources(manifest, publicRoot) {
  const sourceRoot = await validateDirectoryRoot(publicRoot, "public root");
  await preflightSources(manifestAssetPaths(manifest), sourceRoot);
}

async function preflightSources(paths, sourceRoot) {
  for (const relativePath of paths) {
    const source = resolveBeneath(sourceRoot, relativePath, "unsafe asset path");
    await assertSafePathComponents(sourceRoot, source, relativePath);
    const canonical = await realpath(source);
    if (!isBeneath(sourceRoot, canonical)) {
      throw new Error(`unsafe asset path: ${relativePath}`);
    }
  }
}

async function assertSafePathComponents(root, path, relativePath) {
  let current = root;
  const components = relative(root, path).split(sep);
  for (const [index, component] of components.entries()) {
    current = resolve(current, component);
    const stat = await lstat(current);
    const isLeaf = index === components.length - 1;
    if (stat.isSymbolicLink() || (isLeaf ? !stat.isFile() : !stat.isDirectory())) {
      throw new Error(`Character asset source must be a regular file without symlinks: ${relativePath}`);
    }
  }
}

async function ensureDestinationRoot(root) {
  await mkdir(root, { recursive: true });
  return validateDirectoryRoot(root, "destination root");
}

async function ensureSafeDestinationDirectory(root, directory) {
  const relativeDirectory = relative(root, directory);
  if (relativeDirectory === "") {
    return;
  }
  let current = root;
  for (const component of relativeDirectory.split(sep)) {
    current = resolve(current, component);
    await mkdir(current).catch((error) => {
      if (error.code !== "EEXIST") throw error;
    });
    const stat = await lstat(current);
    if (stat.isSymbolicLink() || !stat.isDirectory()) {
      throw new Error(`Unsafe character asset destination directory: ${current}`);
    }
  }
}

async function validateDirectoryRoot(root, label) {
  const path = resolvePath(root);
  const stat = await lstat(path);
  if (stat.isSymbolicLink() || !stat.isDirectory()) {
    throw new Error(`Character asset ${label} must be a directory without symlinks: ${path}`);
  }
  return realpath(path);
}

async function assertRegularFile(path, message) {
  const stat = await lstat(path);
  if (stat.isSymbolicLink() || !stat.isFile()) {
    throw new Error(message);
  }
}

async function compareFiles(source, destination, message) {
  const [sourceBytes, destinationBytes] = await Promise.all([
    readFile(source),
    readFile(destination),
  ]);
  if (!sourceBytes.equals(destinationBytes)) {
    throw new Error(message);
  }
}

async function listInventory(root, prefix = "") {
  const result = [];
  const entries = await readdir(root, { withFileTypes: true });
  entries.sort((left, right) => left.name.localeCompare(right.name, "en"));
  for (const entry of entries) {
    const relativePath = `${prefix}${entry.name}`;
    const path = resolve(root, entry.name);
    const stat = await lstat(path);
    if (stat.isSymbolicLink()) {
      throw new Error(`Character asset inventory contains a symlink: ${relativePath}`);
    }
    if (stat.isDirectory()) {
      result.push(`${relativePath}/`);
      result.push(...await listInventory(path, `${relativePath}/`));
    } else if (stat.isFile()) {
      result.push(relativePath);
    } else {
      throw new Error(`Character asset inventory contains a nonregular file: ${relativePath}`);
    }
  }
  return result.sort();
}

function assetDirectories(paths) {
  const directories = new Set();
  for (const path of paths) {
    const components = path.split("/");
    components.pop();
    let current = "";
    for (const component of components) {
      current = current === "" ? component : `${current}/${component}`;
      directories.add(current);
    }
  }
  return [...directories].sort();
}

function validateAssetPath(path) {
  if (
    typeof path !== "string" ||
    path.length === 0 ||
    isAbsolute(path) ||
    path.includes("\\") ||
    /[\0\r\n]/.test(path) ||
    path.split("/").some((component) => component === "" || component === "." || component === "..")
  ) {
    throw new Error(`unsafe asset path: ${String(path)}`);
  }
  return path;
}

function resolveBeneath(root, relativePath, message) {
  validateAssetPath(relativePath);
  const path = resolve(root, ...relativePath.split("/"));
  if (!isBeneath(root, path)) {
    throw new Error(`${message}: ${relativePath}`);
  }
  return path;
}

function isBeneath(root, path) {
  const child = relative(root, path);
  return child !== "" && child !== ".." && !child.startsWith(`..${sep}`) && !isAbsolute(child);
}

function resolvePath(path) {
  return resolve(path instanceof URL ? path.pathname : path);
}

function shellQuote(value) {
  return `"${value.replaceAll("\\", "\\\\").replaceAll('"', '\\"').replaceAll("$", "\\$").replaceAll("`", "\\`")}"`;
}

function hasExactKeys(value, keys) {
  return isRecord(value) &&
    Object.keys(value).length === keys.length &&
    keys.every((key) => Object.prototype.hasOwnProperty.call(value, key));
}

function isRecord(value) {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isNonEmptyString(value) {
  return typeof value === "string" && value.trim().length > 0;
}

function isUnitInterval(value) {
  return typeof value === "number" && Number.isFinite(value) && value >= 0 && value <= 1;
}

function isFadeMilliseconds(value) {
  return Number.isInteger(value) && value >= 0 && value <= MAX_FADE_MILLISECONDS;
}
