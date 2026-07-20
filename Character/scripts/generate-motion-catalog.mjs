import { lstat, mkdir, readFile, readdir, writeFile } from "node:fs/promises";
import { basename, dirname, isAbsolute, posix, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const ENTRY_KEYS = [
  "availability",
  "id",
  "loop",
  "path",
  "reducedMotionSafe",
  "role",
];
const ROLES = new Set(["idle", "gesture", "dance"]);
const LOOPS = new Set(["repeat", "once"]);
const AVAILABILITIES = new Set([
  "productionPrimary",
  "productionExplicit",
  "auditionOnly",
  "quarantined",
]);
const EXPECTED_COUNTS = new Map([
  ["productionPrimary", 7],
  ["productionExplicit", 0],
  ["auditionOnly", 38],
  ["quarantined", 7],
]);
const PRODUCTION_IDS = [
  "breathing_idle",
  "acknowledging",
  "fist_pump",
  "hand_raising",
  "thinking",
  "thoughtful_head_shake",
  "weight_shift",
];
const QUARANTINED_PATHS = [
  "motions-v2/Idle Transition.vrma",
  "motions/standing_idle.vrma",
  "motions/talking.vrma",
  "motions/thoughtful_head_nod.vrma",
  "motions/thoughtful_head_shake.vrma",
  "motions/arms_hip_hop_dance.vrma",
  "motions/snake_hip_hop_dance.vrma",
];
const COMPONENTS = new Map([
  [5120, { bytes: 1, read: (view, offset) => view.getInt8(offset) }],
  [5121, { bytes: 1, read: (view, offset) => view.getUint8(offset) }],
  [5122, { bytes: 2, read: (view, offset) => view.getInt16(offset, true) }],
  [5123, { bytes: 2, read: (view, offset) => view.getUint16(offset, true) }],
  [5125, { bytes: 4, read: (view, offset) => view.getUint32(offset, true) }],
  [5126, { bytes: 4, read: (view, offset) => view.getFloat32(offset, true) }],
]);
const TYPE_WIDTHS = new Map([
  ["SCALAR", 1],
  ["VEC2", 2],
  ["VEC3", 3],
  ["VEC4", 4],
  ["MAT2", 4],
  ["MAT3", 9],
  ["MAT4", 16],
]);
const GENERATED_PATHS = [
  "src/motionCatalogTypes.generated.ts",
  "src/productionMotionCatalog.generated.ts",
  "src/developmentMotionCatalog.generated.ts",
  "src/quarantinedMotionCatalog.generated.ts",
  "production-motion-assets.txt",
  "XcodeCharacterInputs.xcfilelist",
  "XcodeCharacterOutputs.xcfilelist",
];

export async function compileMotionManifest({
  characterRoot = new URL("../", import.meta.url),
  outputRoot = characterRoot,
  write = true,
} = {}) {
  const manifest = JSON.parse(
    await readFile(new URL("motion-manifest.json", characterRoot), "utf8"),
  );
  const compiled = await validateMotionManifest(manifest, characterRoot);
  const generated = generatedMotionFiles(compiled);
  const stale = [];

  for (const relativePath of GENERATED_PATHS) {
    const expected = generated.get(relativePath);
    if (expected === undefined) {
      throw new Error(`Internal generator error: ${relativePath} is missing`);
    }
    const destination = new URL(relativePath, outputRoot);
    if (write) {
      await mkdir(dirname(fileURLToPath(destination)), { recursive: true });
      await writeFile(destination, expected);
      continue;
    }
    const actual = await readFile(destination, "utf8").catch((error) => {
      if (error?.code === "ENOENT") {
        return null;
      }
      throw error;
    });
    if (actual !== expected) {
      stale.push(relativePath);
    }
  }

  if (stale.length > 0) {
    throw new Error(
      `Generated motion catalog is stale: ${stale.join(", ")}. Run npm run generate:motions.`,
    );
  }
  return compiled;
}

export async function validateMotionManifest(
  manifest,
  characterRoot,
  {
    physicalAssetPaths,
    validateReleaseCounts = true,
    validateAssets = true,
  } = {},
) {
  assertPlainObject(manifest, "manifest");
  assertExactKeys(manifest, ["motions", "version"], "manifest");
  if (manifest.version !== 1) {
    throw new Error("manifest.version must be 1");
  }
  if (!Array.isArray(manifest.motions) || manifest.motions.length === 0) {
    throw new Error("manifest.motions must be a nonempty array");
  }

  const ids = new Set();
  const paths = new Set();
  for (const [index, motion] of manifest.motions.entries()) {
    const label = `manifest.motions[${index}]`;
    assertPlainObject(motion, label);
    assertExactKeys(motion, ENTRY_KEYS, label);
    if (typeof motion.id !== "string" || !/^[a-z][a-z0-9]*(?:_[a-z0-9]+)*$/.test(motion.id)) {
      throw new Error(`${label}.id must be a canonical snake-case identifier`);
    }
    if (ids.has(motion.id)) {
      throw new Error(`${label}.id duplicates ${motion.id}`);
    }
    ids.add(motion.id);
    validateAssetPath(motion.path, label);
    if (paths.has(motion.path)) {
      throw new Error(`${label}.path duplicates ${motion.path}`);
    }
    paths.add(motion.path);
    if (!ROLES.has(motion.role)) {
      throw new Error(`${label}.role is invalid`);
    }
    if (!LOOPS.has(motion.loop)) {
      throw new Error(`${label}.loop is invalid`);
    }
    if ((motion.role === "idle") !== (motion.loop === "repeat")) {
      throw new Error(`${label} has an incompatible role/loop pair`);
    }
    if (!AVAILABILITIES.has(motion.availability)) {
      throw new Error(`${label}.availability is invalid`);
    }
    if (typeof motion.reducedMotionSafe !== "boolean") {
      throw new Error(`${label}.reducedMotionSafe must be boolean`);
    }
  }

  if (validateReleaseCounts) {
    if (manifest.motions.length !== 52) {
      throw new Error(`manifest must contain exactly 52 motions, received ${manifest.motions.length}`);
    }
    for (const [availability, expected] of EXPECTED_COUNTS) {
      const actual = manifest.motions.filter((motion) =>
        motion.availability === availability
      ).length;
      if (actual !== expected) {
        throw new Error(`${availability} must contain ${expected} motions, received ${actual}`);
      }
    }
  }

  const discoveredAssetPaths = physicalAssetPaths ?? (
    validateAssets
      ? await listPhysicalVrmaPaths(new URL("public/", characterRoot))
      : null
  );
  if (discoveredAssetPaths !== null) {
    const declared = [...paths].sort();
    const physical = [...discoveredAssetPaths].sort();
    if (JSON.stringify(declared) !== JSON.stringify(physical)) {
      const omitted = physical.filter((path) => !paths.has(path));
      const missing = declared.filter((path) => !physical.includes(path));
      throw new Error(
        `manifest/physical VRMA inventory differs` +
        `${omitted.length > 0 ? `; unmanifested: ${omitted.join(", ")}` : ""}` +
        `${missing.length > 0 ? `; missing: ${missing.join(", ")}` : ""}`,
      );
    }
  }

  const production = manifest.motions.filter((motion) =>
    motion.availability === "productionPrimary" ||
    motion.availability === "productionExplicit"
  );
  const auditionOnly = manifest.motions.filter((motion) =>
    motion.availability === "auditionOnly"
  );
  const quarantined = manifest.motions.filter((motion) =>
    motion.availability === "quarantined"
  );

  if (validateReleaseCounts) {
    const actualProductionIds = production.map(({ id }) => id);
    if (JSON.stringify(actualProductionIds) !== JSON.stringify(PRODUCTION_IDS)) {
      throw new Error("production motion IDs/order do not match the locked seven-primary cohort");
    }
    if (
      JSON.stringify(quarantined.map(({ path }) => path)) !==
        JSON.stringify(QUARANTINED_PATHS)
    ) {
      throw new Error("quarantined motion paths/order do not match the locked cohort");
    }
  }

  if (validateAssets) {
    const analyses = new Map();
    for (const motion of manifest.motions) {
      const assetUrl = new URL(`public/${motion.path}`, characterRoot);
      const assetPath = fileURLToPath(assetUrl);
      const status = await lstat(assetPath).catch((error) => {
        if (error?.code === "ENOENT") {
          throw new Error(`${motion.path}: asset does not exist`);
        }
        throw error;
      });
      if (status.isSymbolicLink()) {
        throw new Error(`${motion.path}: asset must not be a symlink`);
      }
      if (!status.isFile()) {
        throw new Error(`${motion.path}: asset must be a regular file`);
      }
      analyses.set(motion.id, validateVrma(await readFile(assetPath), motion.path));
    }
    validateProductionCompatibility(production, analyses);
  }

  return {
    version: manifest.version,
    motions: manifest.motions.map((motion) => ({ ...motion })),
    production: production.map((motion) => ({ ...motion })),
    auditionOnly: auditionOnly.map((motion) => ({ ...motion })),
    quarantined: quarantined.map((motion) => ({ ...motion })),
  };
}

export function generatedMotionFiles(compiled) {
  const files = new Map();
  files.set("src/motionCatalogTypes.generated.ts", renderTypeScriptTypes());
  files.set(
    "src/productionMotionCatalog.generated.ts",
    renderProductionTypeScript(compiled.production),
  );
  files.set(
    "src/developmentMotionCatalog.generated.ts",
    renderDevelopmentTypeScript(compiled.auditionOnly),
  );
  files.set(
    "src/quarantinedMotionCatalog.generated.ts",
    renderQuarantinedTypeScript(compiled.quarantined),
  );
  files.set(
    "production-motion-assets.txt",
    `${compiled.production.map(({ path }) => path).join("\n")}\n`,
  );
  files.set("XcodeCharacterInputs.xcfilelist", renderXcodeInputs(compiled));
  files.set("XcodeCharacterOutputs.xcfilelist", renderXcodeOutputs(compiled));
  return files;
}

function validateAssetPath(path, label) {
  if (
    typeof path !== "string" ||
    path.length === 0 ||
    isAbsolute(path) ||
    /^[A-Za-z]:/.test(path) ||
    path.includes("\\") ||
    /^[a-z][a-z0-9+.-]*:/i.test(path) ||
    path.split("/").includes("..") ||
    path.split("/").includes(".") ||
    posix.normalize(path) !== path ||
    !path.endsWith(".vrma")
  ) {
    throw new Error(`${label}.path must be a relative normalized .vrma asset path`);
  }
}

export function validateVrma(buffer, assetPath) {
  if (buffer.length < 28 || buffer.readUInt32LE(0) !== 0x46546c67) {
    throw new Error(`${assetPath}: invalid GLB container`);
  }
  if (buffer.readUInt32LE(4) !== 2 || buffer.readUInt32LE(8) !== buffer.length) {
    throw new Error(`${assetPath}: invalid GLB version or length`);
  }
  let offset = 12;
  const chunks = [];
  while (offset < buffer.length) {
    if (offset + 8 > buffer.length) {
      throw new Error(`${assetPath}: truncated GLB chunk header`);
    }
    const length = buffer.readUInt32LE(offset);
    const type = buffer.readUInt32LE(offset + 4);
    offset += 8;
    if (length === 0 || offset + length > buffer.length) {
      throw new Error(`${assetPath}: invalid GLB chunk length`);
    }
    chunks.push({ type, data: buffer.subarray(offset, offset + length) });
    offset += length;
  }
  if (offset !== buffer.length || chunks.length !== 2 || chunks[0].type !== 0x4e4f534a || chunks[1].type !== 0x004e4942) {
    throw new Error(`${assetPath}: expected one JSON chunk and one binary chunk`);
  }

  let json;
  try {
    json = JSON.parse(chunks[0].data.toString("utf8").replace(/[\0 ]+$/u, ""));
  } catch {
    throw new Error(`${assetPath}: malformed GLB JSON`);
  }
  assertPlainObject(json, `${assetPath} glTF`);
  const binary = chunks[1].data;
  if (!Array.isArray(json.buffers) || json.buffers.length !== 1 || json.buffers[0]?.uri !== undefined) {
    throw new Error(`${assetPath}: VRMA must use one embedded binary buffer`);
  }
  if (!Number.isInteger(json.buffers[0].byteLength) || json.buffers[0].byteLength <= 0 || json.buffers[0].byteLength > binary.length) {
    throw new Error(`${assetPath}: invalid binary buffer length`);
  }
  if (!Array.isArray(json.bufferViews) || !Array.isArray(json.accessors) || json.accessors.length === 0) {
    throw new Error(`${assetPath}: missing buffer views or accessors`);
  }

  const accessorValues = json.accessors.map((accessor, index) =>
    readAccessor(json, binary, accessor, index, assetPath)
  );
  if (!Array.isArray(json.animations) || json.animations.length !== 1) {
    throw new Error(`${assetPath}: expected exactly one animation`);
  }
  if (!Array.isArray(json.nodes) || json.nodes.length === 0) {
    throw new Error(`${assetPath}: nodes are missing`);
  }
  if (!Array.isArray(json.extensionsUsed) || !json.extensionsUsed.includes("VRMC_vrm_animation")) {
    throw new Error(`${assetPath}: VRMC_vrm_animation is not declared`);
  }
  const extension = json.extensions?.VRMC_vrm_animation;
  if (extension?.specVersion !== "1.0") {
    throw new Error(`${assetPath}: unsupported VRMC_vrm_animation version`);
  }
  const humanBones = extension.humanoid?.humanBones;
  if (typeof humanBones !== "object" || humanBones === null) {
    throw new Error(`${assetPath}: humanoid mapping is missing`);
  }
  const humanoidNodes = new Set();
  for (const [bone, definition] of Object.entries(humanBones)) {
    if (!Number.isInteger(definition?.node) || definition.node < 0 || definition.node >= json.nodes.length) {
      throw new Error(`${assetPath}: humanoid bone ${bone} has an invalid node`);
    }
    humanoidNodes.add(definition.node);
  }
  const hipsNode = humanBones.hips?.node;
  if (!Number.isInteger(hipsNode)) {
    throw new Error(`${assetPath}: humanoid hips mapping is missing`);
  }

  const animation = json.animations[0];
  if (!Array.isArray(animation.samplers) || animation.samplers.length === 0 || !Array.isArray(animation.channels) || animation.channels.length === 0) {
    throw new Error(`${assetPath}: animation is empty`);
  }
  let duration = 0;
  let humanoidChannels = 0;
  let rootTranslations = null;
  let rootRotations = null;
  for (const [index, sampler] of animation.samplers.entries()) {
    if (!Number.isInteger(sampler.input) || !Number.isInteger(sampler.output) || sampler.input < 0 || sampler.output < 0 || sampler.input >= accessorValues.length || sampler.output >= accessorValues.length) {
      throw new Error(`${assetPath}: sampler ${index} has malformed accessor indices`);
    }
    const inputAccessor = json.accessors[sampler.input];
    const outputAccessor = json.accessors[sampler.output];
    const input = accessorValues[sampler.input];
    const output = accessorValues[sampler.output];
    if (inputAccessor.type !== "SCALAR" || input.length === 0) {
      throw new Error(`${assetPath}: sampler ${index} has invalid time data`);
    }
    const interpolation = sampler.interpolation ?? "LINEAR";
    const multiplier = interpolation === "CUBICSPLINE" ? 3 : 1;
    if (!["LINEAR", "STEP", "CUBICSPLINE"].includes(interpolation) || outputAccessor.count !== inputAccessor.count * multiplier) {
      throw new Error(`${assetPath}: sampler ${index} has incompatible sample counts`);
    }
    let previous = -Infinity;
    for (const [sampleIndex, sample] of input.entries()) {
      const time = sample[0];
      if (time < 0 || time <= previous) {
        throw new Error(`${assetPath}: sampler ${index} times are not strictly increasing at ${sampleIndex}`);
      }
      previous = time;
    }
    duration = Math.max(duration, input.at(-1)[0]);
    if (output.length === 0) {
      throw new Error(`${assetPath}: sampler ${index} output is empty`);
    }
  }
  for (const [index, channel] of animation.channels.entries()) {
    if (!Number.isInteger(channel.sampler) || channel.sampler < 0 || channel.sampler >= animation.samplers.length) {
      throw new Error(`${assetPath}: channel ${index} has an invalid sampler`);
    }
    const node = channel.target?.node;
    const path = channel.target?.path;
    if (!Number.isInteger(node) || node < 0 || node >= json.nodes.length || !["translation", "rotation", "scale", "weights"].includes(path)) {
      throw new Error(`${assetPath}: channel ${index} has an invalid target`);
    }
    const sampler = animation.samplers[channel.sampler];
    const outputAccessor = json.accessors[sampler.output];
    if ((path === "translation" || path === "scale") && outputAccessor.type !== "VEC3") {
      throw new Error(`${assetPath}: channel ${index} requires VEC3 output`);
    }
    if (path === "rotation" && outputAccessor.type !== "VEC4") {
      throw new Error(`${assetPath}: channel ${index} requires VEC4 output`);
    }
    if (humanoidNodes.has(node) && (path === "translation" || path === "rotation")) {
      if (path === "translation" && node !== hipsNode) {
        throw new Error(`${assetPath}: non-hips humanoid translation is forbidden`);
      }
      humanoidChannels += 1;
    }
    if (node === hipsNode && path === "translation") {
      const values = accessorValues[sampler.output];
      const interpolation = sampler.interpolation ?? "LINEAR";
      rootTranslations = keyframeEndpoints(values, interpolation);
    }
    if (node === hipsNode && path === "rotation") {
      const values = accessorValues[sampler.output];
      const interpolation = sampler.interpolation ?? "LINEAR";
      rootRotations = keyframeEndpoints(values, interpolation);
    }
  }
  if (
    !Number.isFinite(duration) ||
    duration <= 0 ||
    humanoidChannels === 0 ||
    rootTranslations === null ||
    rootRotations === null
  ) {
    throw new Error(`${assetPath}: animation must have positive-duration humanoid root motion`);
  }
  return {
    duration,
    hasExpressions: extension.expressions !== undefined,
    hasLookAt: extension.lookAt !== undefined,
    rootRotations,
    rootTranslations,
  };
}

function readAccessor(json, binary, accessor, index, assetPath) {
  assertPlainObject(accessor, `${assetPath} accessor ${index}`);
  if (accessor.sparse !== undefined || !Number.isInteger(accessor.bufferView) || accessor.bufferView < 0 || accessor.bufferView >= json.bufferViews.length) {
    throw new Error(`${assetPath}: accessor ${index} has unsupported or invalid storage`);
  }
  const component = COMPONENTS.get(accessor.componentType);
  const width = TYPE_WIDTHS.get(accessor.type);
  if (component === undefined || width === undefined || !Number.isInteger(accessor.count) || accessor.count <= 0) {
    throw new Error(`${assetPath}: accessor ${index} has invalid shape`);
  }
  const bufferView = json.bufferViews[accessor.bufferView];
  assertPlainObject(bufferView, `${assetPath} bufferView ${accessor.bufferView}`);
  if (bufferView.buffer !== 0 || !Number.isInteger(bufferView.byteLength) || bufferView.byteLength <= 0) {
    throw new Error(`${assetPath}: accessor ${index} references an invalid buffer view`);
  }
  const viewOffset = bufferView.byteOffset ?? 0;
  const accessorOffset = accessor.byteOffset ?? 0;
  const packedSize = component.bytes * width;
  const stride = bufferView.byteStride ?? packedSize;
  if (![viewOffset, accessorOffset, stride].every(Number.isInteger) || viewOffset < 0 || accessorOffset < 0 || stride < packedSize || stride % component.bytes !== 0) {
    throw new Error(`${assetPath}: accessor ${index} has invalid offsets or stride`);
  }
  const finalByte = viewOffset + accessorOffset + stride * (accessor.count - 1) + packedSize;
  if (viewOffset + bufferView.byteLength > binary.length || finalByte > viewOffset + bufferView.byteLength) {
    throw new Error(`${assetPath}: accessor ${index} exceeds binary bounds`);
  }
  const data = new DataView(binary.buffer, binary.byteOffset, binary.byteLength);
  const values = [];
  for (let element = 0; element < accessor.count; element += 1) {
    const row = [];
    for (let componentIndex = 0; componentIndex < width; componentIndex += 1) {
      const value = component.read(
        data,
        viewOffset + accessorOffset + element * stride + componentIndex * component.bytes,
      );
      if (!Number.isFinite(value)) {
        throw new Error(`${assetPath}: accessor ${index} contains non-finite data`);
      }
      row.push(value);
    }
    values.push(row);
  }
  return values;
}

function validateProductionCompatibility(production, analyses) {
  const idle = analyses.get("breathing_idle");
  if (idle === undefined) {
    throw new Error("production primary idle analysis is missing");
  }
  for (const motion of production) {
    const analysis = analyses.get(motion.id);
    if (analysis === undefined) {
      throw new Error(`${motion.path}: structural analysis is missing`);
    }
    if (analysis.hasExpressions || analysis.hasLookAt) {
      throw new Error(`${motion.path}: production motion owns expression or look-at tracks`);
    }
    for (const [position, values] of Object.entries(analysis.rootTranslations)) {
      if (distance(values, idle.rootTranslations[position]) > 0.03) {
        throw new Error(`${motion.path}: ${position} root translation exceeds the shared 3 cm gate`);
      }
    }
    if (
      motion.loop === "repeat" &&
      (
        distance(analysis.rootTranslations.first, analysis.rootTranslations.last) > 0.005 ||
        quaternionAngleDegrees(
          analysis.rootRotations.first,
          analysis.rootRotations.last,
        ) > 2
      )
    ) {
      throw new Error(`${motion.path}: repeating hips root exceeds the 5 mm / 2 degree seam gate`);
    }
  }
}

function renderTypeScriptTypes() {
  return `// Generated by scripts/generate-motion-catalog.mjs. Do not edit.\n\n` +
    `export type MotionRole = "idle" | "gesture" | "dance";\n` +
    `export type MotionLoop = "repeat" | "once";\n` +
    `export type MotionAvailability = "productionPrimary" | "productionExplicit" | "auditionOnly" | "quarantined";\n\n` +
    `export interface MotionDefinition {\n  readonly id: string;\n  readonly path: string;\n  readonly label: string;\n  readonly role: MotionRole;\n  readonly loop: MotionLoop;\n  readonly availability: MotionAvailability;\n  readonly reducedMotionSafe: boolean;\n}\n`;
}

function renderProductionTypeScript(motions) {
  return generatedHeader() +
    `import type { MotionDefinition } from "./motionCatalogTypes.generated";\n\n` +
    `export const PRODUCTION_MOTIONS = ${renderMotionDefinitions(motions)} as const satisfies readonly MotionDefinition[];\n\n` +
    `export type ProductionMotionId = (typeof PRODUCTION_MOTIONS)[number]["id"];\n`;
}

function renderDevelopmentTypeScript(motions) {
  return generatedHeader() +
    `import { PRODUCTION_MOTIONS } from "./productionMotionCatalog.generated";\n` +
    `import type { MotionDefinition } from "./motionCatalogTypes.generated";\n\n` +
    `export const AUDITION_ONLY_MOTIONS = ${renderMotionDefinitions(motions)} as const satisfies readonly MotionDefinition[];\n\n` +
    `export const DEVELOPMENT_MOTIONS = [...PRODUCTION_MOTIONS, ...AUDITION_ONLY_MOTIONS] as const;\n\n` +
    `export type AuditionOnlyMotionId = (typeof AUDITION_ONLY_MOTIONS)[number]["id"];\n` +
    `export type DevelopmentMotionId = (typeof DEVELOPMENT_MOTIONS)[number]["id"];\n`;
}

function renderQuarantinedTypeScript(motions) {
  return generatedHeader() +
    `import type { MotionDefinition } from "./motionCatalogTypes.generated";\n\n` +
    `export const QUARANTINED_MOTIONS = ${renderMotionDefinitions(motions)} as const satisfies readonly MotionDefinition[];\n\n` +
    `export type QuarantinedMotionId = (typeof QUARANTINED_MOTIONS)[number]["id"];\n`;
}

function generatedHeader() {
  return `// Generated by scripts/generate-motion-catalog.mjs. Do not edit.\n\n`;
}

function renderMotionDefinitions(motions) {
  return JSON.stringify(
    motions.map((motion) => ({
      ...motion,
      label: basename(motion.path, ".vrma"),
    })),
    null,
    2,
  );
}

async function listPhysicalVrmaPaths(publicRoot) {
  const rootPath = fileURLToPath(publicRoot);
  const result = [];
  async function visit(directory, prefix) {
    for (const entry of await readdir(directory, { withFileTypes: true })) {
      const relativePath = prefix.length === 0
        ? entry.name
        : `${prefix}/${entry.name}`;
      const absolutePath = resolve(directory, entry.name);
      if (entry.isSymbolicLink()) {
        if (relativePath.endsWith(".vrma")) {
          throw new Error(`${relativePath}: physical VRMA must not be a symlink`);
        }
        continue;
      }
      if (entry.isDirectory()) {
        await visit(absolutePath, relativePath);
      } else if (entry.isFile() && relativePath.endsWith(".vrma")) {
        result.push(relativePath);
      }
    }
  }
  await visit(rootPath, "");
  return result;
}

function renderXcodeInputs(compiled) {
  const root = "$(SRCROOT)/Character";
  return [
    `${root}/scripts/build-xcode-resources.sh`,
    `${root}/production-motion-assets.txt`,
    `${root}/Embedded/production.html`,
    `${root}/Embedded/assets/character.js`,
    `${root}/Embedded/assets/production.css`,
    `${root}/public/models/female.vrm`,
    `${root}/public/models/male.vrm`,
    ...compiled.production.map(({ path }) => `${root}/public/${path}`),
  ].join("\n") + "\n";
}

function renderXcodeOutputs(compiled) {
  const root = "$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character";
  const directories = new Set([`${root}`, `${root}/assets`, `${root}/models`]);
  for (const { path } of compiled.production) {
    directories.add(`${root}/${posix.dirname(path)}`);
  }
  return [
    ...directories,
    `${root}/production.html`,
    `${root}/assets/character.js`,
    `${root}/assets/production.css`,
    `${root}/models/female.vrm`,
    `${root}/models/male.vrm`,
    ...compiled.production.map(({ path }) => `${root}/${path}`),
  ].join("\n") + "\n";
}

function assertPlainObject(value, label) {
  if (typeof value !== "object" || value === null || Array.isArray(value) || Object.getPrototypeOf(value) !== Object.prototype) {
    throw new Error(`${label} must be an object`);
  }
}

function assertExactKeys(value, expected, label) {
  const actual = Object.keys(value).sort();
  const sortedExpected = [...expected].sort();
  if (JSON.stringify(actual) !== JSON.stringify(sortedExpected)) {
    throw new Error(`${label} has unexpected or missing fields`);
  }
}

function distance(a, b) {
  return Math.hypot(a[0] - b[0], a[1] - b[1], a[2] - b[2]);
}

export function keyframeEndpoints(values, interpolation) {
  if (interpolation === "CUBICSPLINE") {
    if (values.length < 3 || values.length % 3 !== 0) {
      throw new Error("CUBICSPLINE accessor has malformed tangent/value triplets");
    }
    return { first: values[1], last: values[values.length - 2] };
  }
  return { first: values[0], last: values.at(-1) };
}

function quaternionAngleDegrees(a, b) {
  const aLength = Math.hypot(...a);
  const bLength = Math.hypot(...b);
  if (aLength === 0 || bLength === 0) {
    return Number.POSITIVE_INFINITY;
  }
  const dot = Math.min(1, Math.abs(
    a.reduce((sum, value, index) => sum + value * b[index], 0) /
      (aLength * bLength),
  ));
  return 2 * Math.acos(dot) * 180 / Math.PI;
}

const invokedPath = process.argv[1] === undefined
  ? null
  : pathToFileURL(resolve(process.argv[1])).href;
if (invokedPath === import.meta.url) {
  const arguments_ = process.argv.slice(2);
  if (arguments_.length > 1 || (arguments_.length === 1 && arguments_[0] !== "--check")) {
    console.error("usage: generate-motion-catalog.mjs [--check]");
    process.exitCode = 64;
  } else {
    await compileMotionManifest({ write: arguments_[0] !== "--check" });
    console.log(arguments_[0] === "--check"
      ? "Verified generated motion catalog freshness."
      : "Generated motion catalog and Xcode file lists.");
  }
}
