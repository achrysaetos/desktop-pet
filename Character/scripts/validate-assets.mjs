import { createHash } from "node:crypto";
import { lstat, readFile, realpath } from "node:fs/promises";
import { isAbsolute, relative, resolve } from "node:path";
import { pathToFileURL } from "node:url";

const REQUIRED_AVATAR_IDS = ["female", "male"];
const REQUIRED_MOTION_IDS = [
  "standing_idle",
  "talking",
  "arms_hip_hop_dance",
  "snake_hip_hop_dance",
  "thoughtful_head_nod",
  "thoughtful_head_shake",
];
const REQUIRED_AVATAR_EXTENSIONS = [
  "VRMC_vrm",
  "VRMC_springBone",
  "VRMC_materials_mtoon",
];
const REQUIRED_EXPRESSION_PRESETS = [
  "happy",
  "sad",
  "surprised",
  "blink",
  "aa",
  "ih",
  "ou",
  "ee",
  "oh",
];
const REQUIRED_HUMAN_BONES = [
  "hips",
  "spine",
  "head",
  "leftUpperLeg",
  "leftLowerLeg",
  "leftFoot",
  "rightUpperLeg",
  "rightLowerLeg",
  "rightFoot",
  "leftUpperArm",
  "leftLowerArm",
  "leftHand",
  "rightUpperArm",
  "rightLowerArm",
  "rightHand",
];
const PERMISSIVE_MODIFICATION_VALUES = new Set([
  "allowModification",
  "allowModificationRedistribution",
]);
export const ACCEPTED_VRM_LICENSE_URLS = Object.freeze(["https://vrm.dev/licenses/1.0/"]);

export class AssetValidationError extends Error {
  constructor(message) {
    super(message);
    this.name = "AssetValidationError";
  }
}

export async function validateProductionAssets({
  manifestPath,
  assetsRoot,
  maximumBytes = 25_000_000,
}) {
  if (!Number.isSafeInteger(maximumBytes) || maximumBytes <= 0) {
    throw new AssetValidationError("maximumBytes must be a positive safe integer");
  }

  const manifest = await readManifest(manifestPath);
  assertExactIDs(manifest.avatars, REQUIRED_AVATAR_IDS, "avatar");
  assertExactIDs(manifest.motions, REQUIRED_MOTION_IDS, "motion");
  assertUniqueAssets([...manifest.avatars, ...manifest.motions]);

  const canonicalRoot = await realpath(assetsRoot);
  let totalBytes = 0;

  for (const [index, entry] of manifest.avatars.entries()) {
    totalBytes += await validateEntry({
      entry,
      index,
      collection: "avatars",
      canonicalRoot,
      assetType: "avatar",
    });
  }

  for (const [index, entry] of manifest.motions.entries()) {
    totalBytes += await validateEntry({
      entry,
      index,
      collection: "motions",
      canonicalRoot,
      assetType: "motion",
    });
  }

  if (totalBytes >= maximumBytes) {
    throw new AssetValidationError(
      `Production character assets must be less than ${maximumBytes} bytes; found ${totalBytes}`,
    );
  }

  return {
    avatarIDs: manifest.avatars.map(({ id }) => id),
    motionIDs: manifest.motions.map(({ id }) => id),
    totalBytes,
  };
}

async function readManifest(manifestPath) {
  let value;
  try {
    value = JSON.parse(await readFile(manifestPath, "utf8"));
  } catch (error) {
    throw new AssetValidationError(
      `Unable to read production asset manifest: ${errorMessage(error)}`,
    );
  }

  if (!isRecord(value) || value.schemaVersion !== 1) {
    throw new AssetValidationError("Production asset manifest must use schemaVersion 1");
  }
  if (!Array.isArray(value.avatars) || !Array.isArray(value.motions)) {
    throw new AssetValidationError("Production asset manifest must contain avatar and motion arrays");
  }
  return value;
}

function assertExactIDs(entries, required, singularName) {
  const actual = entries.map((entry) => (isRecord(entry) ? entry.id : undefined));
  if (actual.length !== required.length || actual.some((id, index) => id !== required[index])) {
    throw new AssetValidationError(
      `Production manifest must contain the exact ${singularName} IDs in order: ${required.join(", ")}`,
    );
  }
}

function assertUniqueAssets(entries) {
  const files = new Set();
  const digests = new Set();
  for (const entry of entries) {
    if (!isRecord(entry) || typeof entry.file !== "string" || typeof entry.sha256 !== "string") {
      continue;
    }
    if (files.has(entry.file) || digests.has(entry.sha256)) {
      throw new AssetValidationError(
        "Production assets must reference unique files and binary content",
      );
    }
    files.add(entry.file);
    digests.add(entry.sha256);
  }
}

async function validateEntry({
  entry,
  index,
  collection,
  canonicalRoot,
  assetType,
}) {
  const label = `${collection}[${index}]`;
  if (!isRecord(entry)) {
    throw new AssetValidationError(`${label} must be an object`);
  }

  for (const key of ["id", "file", "sha256", "attribution", "provenance", "license"]) {
    if (typeof entry[key] !== "string" || entry[key].trim() === "") {
      throw new AssetValidationError(`${label}.${key} must be a non-empty string`);
    }
  }
  if (!/^[a-f0-9]{64}$/.test(entry.sha256)) {
    throw new AssetValidationError(`${label}.sha256 must be a lowercase SHA-256 digest`);
  }
  if (
    !isRecord(entry.rights) ||
    entry.rights.allowRedistribution !== true ||
    entry.rights.allowModification !== true
  ) {
    throw new AssetValidationError(
      `${label}.rights must allow redistribution and modification`,
    );
  }

  const expectedExtension = assetType === "avatar" ? ".vrm" : ".vrma";
  if (!entry.file.endsWith(expectedExtension)) {
    throw new AssetValidationError(`${label}.file must end in ${expectedExtension}`);
  }

  const filePath = await resolveAssetPath(canonicalRoot, entry.file, label);
  const body = await readFile(filePath);
  const digest = createHash("sha256").update(body).digest("hex");
  if (digest !== entry.sha256) {
    throw new AssetValidationError(`${label} SHA-256 mismatch for ${entry.file}`);
  }

  const glb = parseGlb(body, label);
  rejectExternalResources(glb.json, label);
  if (assetType === "avatar") {
    validateAvatar(glb.json, label);
  } else {
    validateMotion(glb.json, glb.binaryByteLength, label);
  }
  return body.byteLength;
}

async function resolveAssetPath(canonicalRoot, file, label) {
  if (isAbsolute(file)) {
    throw new AssetValidationError(`${label}.file must remain inside the production asset root`);
  }
  const candidate = resolve(canonicalRoot, file);
  const candidateRelative = relative(canonicalRoot, candidate);
  if (candidateRelative.startsWith("..") || isAbsolute(candidateRelative)) {
    throw new AssetValidationError(`${label}.file must remain inside the production asset root`);
  }

  const information = await lstat(candidate);
  if (information.isSymbolicLink() || !information.isFile()) {
    throw new AssetValidationError(`${label}.file must be a regular, non-symbolic file`);
  }
  const canonicalCandidate = await realpath(candidate);
  const canonicalRelative = relative(canonicalRoot, canonicalCandidate);
  if (canonicalRelative.startsWith("..") || isAbsolute(canonicalRelative)) {
    throw new AssetValidationError(`${label}.file must remain inside the production asset root`);
  }
  return canonicalCandidate;
}

function parseGlb(body, label) {
  if (
    body.byteLength < 20 ||
    body.readUInt32LE(0) !== 0x46546c67 ||
    body.readUInt32LE(4) !== 2 ||
    body.readUInt32LE(8) !== body.byteLength ||
    body.readUInt32LE(16) !== 0x4e4f534a
  ) {
    throw new AssetValidationError(`${label}.file must be a valid GLB 2.0 container`);
  }
  const jsonLength = body.readUInt32LE(12);
  if (jsonLength <= 0 || 20 + jsonLength > body.byteLength) {
    throw new AssetValidationError(`${label}.file contains an invalid JSON chunk`);
  }
  try {
    const json = JSON.parse(body.subarray(20, 20 + jsonLength).toString("utf8").trim());
    if (!isRecord(json)) {
      throw new Error("root must be an object");
    }
    const binaryOffset = 20 + jsonLength;
    if (binaryOffset === body.byteLength) {
      return { json, binaryByteLength: 0 };
    }
    if (
      binaryOffset + 8 > body.byteLength ||
      body.readUInt32LE(binaryOffset + 4) !== 0x004e4942
    ) {
      throw new Error("invalid BIN chunk");
    }
    const binaryByteLength = body.readUInt32LE(binaryOffset);
    if (binaryOffset + 8 + binaryByteLength !== body.byteLength) {
      throw new Error("BIN chunk length does not match container");
    }
    return { json, binaryByteLength };
  } catch (error) {
    throw new AssetValidationError(`${label}.file contains invalid glTF JSON: ${errorMessage(error)}`);
  }
}

function rejectExternalResources(glb, label) {
  for (const resource of [...(glb.buffers ?? []), ...(glb.images ?? [])]) {
    if (isRecord(resource) && typeof resource.uri === "string") {
      throw new AssetValidationError(`${label}.file contains an external resource URI`);
    }
  }
}

function validateAvatar(glb, label) {
  const extensionsUsed = Array.isArray(glb.extensionsUsed) ? glb.extensionsUsed : [];
  for (const name of REQUIRED_AVATAR_EXTENSIONS) {
    if (!extensionsUsed.includes(name)) {
      throw new AssetValidationError(`${label}.file is missing required extension ${name}`);
    }
  }

  const vrm = glb.extensions?.VRMC_vrm;
  if (
    !isRecord(vrm) ||
    vrm.specVersion !== "1.0" ||
    !isRecord(vrm.expressions) ||
    !isRecord(vrm.lookAt)
  ) {
    throw new AssetValidationError(
      `${label}.file must contain VRM 1.0 humanoid, expressions, and look-at metadata`,
    );
  }
  validateHumanoid(vrm.humanoid, glb.nodes, label);

  const presets = vrm.expressions.preset;
  if (
    !isRecord(presets) ||
    REQUIRED_EXPRESSION_PRESETS.some((preset) => !isRecord(presets[preset]))
  ) {
    throw new AssetValidationError(
      `${label}.file is missing required facial expression presets: ${REQUIRED_EXPRESSION_PRESETS.join(", ")}`,
    );
  }
  if (
    !["bone", "expression"].includes(vrm.lookAt.type) ||
    !isFiniteVector(vrm.lookAt.offsetFromHeadBone, 3)
  ) {
    throw new AssetValidationError(`${label}.file contains invalid VRM look-at metadata`);
  }

  const springBone = glb.extensions?.VRMC_springBone;
  if (
    !isRecord(springBone) ||
    springBone.specVersion !== "1.0" ||
    !Array.isArray(springBone.springs) ||
    springBone.springs.length === 0
  ) {
    throw new AssetValidationError(`${label}.file must contain VRM 1.0 spring-bone joints`);
  }
  for (const spring of springBone.springs) {
    validateSpring(spring, glb.nodes, label);
  }

  if (
    !Array.isArray(glb.materials) ||
    !glb.materials.some((material) => isRecord(material?.extensions?.VRMC_materials_mtoon))
  ) {
    throw new AssetValidationError(`${label}.file must contain a compatible MToon material`);
  }

  const meta = vrm.meta;
  if (
    !isRecord(meta) ||
    typeof meta.name !== "string" ||
    meta.name.trim() === "" ||
    !Array.isArray(meta.authors) ||
    meta.authors.length === 0 ||
    meta.authors.some((author) => typeof author !== "string" || author.trim() === "") ||
    typeof meta.licenseUrl !== "string" ||
    meta.licenseUrl.trim() === ""
  ) {
    throw new AssetValidationError(`${label}.file must contain attribution and license metadata`);
  }
  if (!ACCEPTED_VRM_LICENSE_URLS.includes(meta.licenseUrl)) {
    throw new AssetValidationError(`${label}.file license URL is not accepted by the VRM loader`);
  }
  if (meta.allowRedistribution !== true) {
    throw new AssetValidationError(
      meta.allowRedistribution === false
        ? `${label}.file embedded metadata forbids redistribution`
        : `${label}.file embedded metadata must explicitly allow redistribution`,
    );
  }
  if (!PERMISSIVE_MODIFICATION_VALUES.has(meta.modification)) {
    throw new AssetValidationError(
      meta.modification === "prohibited"
        ? `${label}.file embedded metadata forbids modification`
        : `${label}.file embedded metadata must explicitly allow modification`,
    );
  }
}

function validateMotion(glb, binaryByteLength, label) {
  const animation = glb.extensions?.VRMC_vrm_animation;
  if (
    !Array.isArray(glb.extensionsUsed) ||
    !glb.extensionsUsed.includes("VRMC_vrm_animation") ||
    !isRecord(animation) ||
    animation.specVersion !== "1.0"
  ) {
    throw new AssetValidationError(`${label}.file must contain VRM Animation 1.0 humanoid metadata`);
  }
  const humanoidNodes = validateHumanoid(animation.humanoid, glb.nodes, label);

  if (
    !Array.isArray(glb.animations) ||
    glb.animations.length === 0 ||
    glb.animations.some(
      (clip) =>
        !isRecord(clip) ||
        !Array.isArray(clip.channels) ||
        clip.channels.length === 0 ||
        !Array.isArray(clip.samplers) ||
        clip.samplers.length === 0,
    )
  ) {
    throw new AssetValidationError(`${label}.file must contain at least one animation channel`);
  }
  validateAnimationData(glb, binaryByteLength, humanoidNodes, label);
}

function validateHumanoid(humanoid, nodes, label) {
  const humanBones = isRecord(humanoid) ? humanoid.humanBones : undefined;
  if (!isRecord(humanBones) || !Array.isArray(nodes)) {
    throw new AssetValidationError(`${label}.file must contain humanoid bone mappings`);
  }
  for (const requiredBone of REQUIRED_HUMAN_BONES) {
    if (!isRecord(humanBones[requiredBone])) {
      throw new AssetValidationError(
        `${label}.file is missing required humanoid bone ${requiredBone}`,
      );
    }
  }
  for (const mapping of Object.values(humanBones)) {
    if (
      !isRecord(mapping) ||
      !Number.isSafeInteger(mapping.node) ||
      mapping.node < 0 ||
      mapping.node >= nodes.length
    ) {
      throw new AssetValidationError(`${label}.file contains an invalid humanoid node mapping`);
    }
  }
  return new Set(Object.values(humanBones).map((mapping) => mapping.node));
}

function validateSpring(spring, nodes, label) {
  if (
    !isRecord(spring) ||
    !Array.isArray(spring.joints) ||
    spring.joints.length < 2 ||
    !Array.isArray(nodes)
  ) {
    throw new AssetValidationError(`${label}.file must contain VRM 1.0 spring-bone joints`);
  }
  for (const joint of spring.joints) {
    if (
      !isRecord(joint) ||
      !Number.isSafeInteger(joint.node) ||
      joint.node < 0 ||
      joint.node >= nodes.length
    ) {
      throw new AssetValidationError(`${label}.file contains an invalid spring-bone joint node`);
    }
    for (const key of ["hitRadius", "stiffness", "gravityPower", "dragForce"]) {
      if (!(key in joint)) {
        throw new AssetValidationError(
          `${label}.file is missing required spring-bone joint values`,
        );
      }
      if (!Number.isFinite(joint[key]) || joint[key] < 0) {
        throw new AssetValidationError(`${label}.file contains invalid spring-bone joint values`);
      }
    }
    if (
      "dragForce" in joint &&
      (!Number.isFinite(joint.dragForce) || joint.dragForce < 0 || joint.dragForce > 1)
    ) {
      throw new AssetValidationError(`${label}.file contains invalid spring-bone joint values`);
    }
    if ("gravityDir" in joint && !isFiniteVector(joint.gravityDir, 3)) {
      throw new AssetValidationError(`${label}.file contains invalid spring-bone joint values`);
    }
  }
}

function validateAnimationData(glb, binaryByteLength, humanoidNodes, label) {
  if (
    !Array.isArray(glb.buffers) ||
    glb.buffers.length !== 1 ||
    !isRecord(glb.buffers[0]) ||
    !Number.isSafeInteger(glb.buffers[0].byteLength) ||
    glb.buffers[0].byteLength <= 0 ||
    glb.buffers[0].byteLength > binaryByteLength ||
    !Array.isArray(glb.bufferViews) ||
    !Array.isArray(glb.accessors)
  ) {
    throw new AssetValidationError(`${label}.file must contain embedded animation buffer data`);
  }

  const accessors = glb.accessors.map((accessor, index) =>
    validateAccessor(
      accessor,
      index,
      glb.bufferViews,
      glb.buffers[0].byteLength,
      binaryByteLength,
      label,
    ),
  );
  for (const clip of glb.animations) {
    for (const channel of clip.channels) {
      if (
        !isRecord(channel) ||
        !Number.isSafeInteger(channel.sampler) ||
        channel.sampler < 0 ||
        channel.sampler >= clip.samplers.length ||
        !isRecord(channel.target) ||
        !Number.isSafeInteger(channel.target.node) ||
        channel.target.node < 0 ||
        channel.target.node >= glb.nodes.length ||
        !["translation", "rotation"].includes(channel.target.path)
      ) {
        throw new AssetValidationError(`${label}.file contains an invalid animation channel`);
      }
      if (!humanoidNodes.has(channel.target.node)) {
        throw new AssetValidationError(
          `${label}.file animation channels must target a mapped humanoid node`,
        );
      }
      const sampler = clip.samplers[channel.sampler];
      if (
        !isRecord(sampler) ||
        !Number.isSafeInteger(sampler.input) ||
        !Number.isSafeInteger(sampler.output) ||
        sampler.input < 0 ||
        sampler.output < 0 ||
        sampler.input >= accessors.length ||
        sampler.output >= accessors.length
      ) {
        throw new AssetValidationError(`${label}.file contains an invalid animation accessor index`);
      }
      const input = accessors[sampler.input];
      const output = accessors[sampler.output];
      const expectedOutputType = channel.target.path === "rotation" ? "VEC4" : "VEC3";
      if (
        input.type !== "SCALAR" ||
        output.type !== expectedOutputType ||
        input.count !== output.count
      ) {
        throw new AssetValidationError(`${label}.file contains incompatible animation accessors`);
      }
    }
  }
}

function validateAccessor(
  accessor,
  index,
  bufferViews,
  declaredBufferByteLength,
  binaryByteLength,
  label,
) {
  if (
    !isRecord(accessor) ||
    accessor.componentType !== 5126 ||
    !Number.isSafeInteger(accessor.count) ||
    accessor.count < 2 ||
    !["SCALAR", "VEC3", "VEC4"].includes(accessor.type) ||
    !Number.isSafeInteger(accessor.bufferView) ||
    accessor.bufferView < 0 ||
    accessor.bufferView >= bufferViews.length
  ) {
    throw new AssetValidationError(`${label}.file contains invalid animation accessor ${index}`);
  }
  const view = bufferViews[accessor.bufferView];
  if (
    !isRecord(view) ||
    view.buffer !== 0 ||
    !Number.isSafeInteger(view.byteLength) ||
    view.byteLength <= 0
  ) {
    throw new AssetValidationError(`${label}.file contains invalid animation buffer view`);
  }
  const viewOffset = view.byteOffset ?? 0;
  const accessorOffset = accessor.byteOffset ?? 0;
  const components = { SCALAR: 1, VEC3: 3, VEC4: 4 }[accessor.type];
  const elementBytes = components * 4;
  const stride = view.byteStride ?? elementBytes;
  const accessorEnd = accessorOffset + (accessor.count - 1) * stride + elementBytes;
  if (
    !Number.isSafeInteger(viewOffset) ||
    viewOffset < 0 ||
    !Number.isSafeInteger(accessorOffset) ||
    accessorOffset < 0 ||
    !Number.isSafeInteger(stride) ||
    stride < elementBytes ||
    viewOffset + view.byteLength > declaredBufferByteLength ||
    viewOffset + view.byteLength > binaryByteLength ||
    accessorEnd > view.byteLength
  ) {
    throw new AssetValidationError(`${label}.file contains out-of-bounds animation data`);
  }
  return { count: accessor.count, type: accessor.type };
}

function isFiniteVector(value, expectedLength) {
  return (
    Array.isArray(value) &&
    value.length === expectedLength &&
    value.every((component) => typeof component === "number" && Number.isFinite(component))
  );
}

function isRecord(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function errorMessage(error) {
  return error instanceof Error ? error.message : String(error);
}

async function runCommandLine() {
  const argumentsByName = new Map();
  for (let index = 2; index < process.argv.length; index += 2) {
    argumentsByName.set(process.argv[index], process.argv[index + 1]);
  }
  const manifestPath = argumentsByName.get("--manifest");
  const assetsRoot = argumentsByName.get("--root");
  const maximumBytes = Number(argumentsByName.get("--max-bytes") ?? 25_000_000);
  if (!manifestPath || !assetsRoot) {
    throw new AssetValidationError(
      "Usage: node validate-assets.mjs --manifest <path> --root <path> [--max-bytes <bytes>]",
    );
  }
  const result = await validateProductionAssets({ manifestPath, assetsRoot, maximumBytes });
  process.stdout.write(
    `Validated ${result.avatarIDs.length} avatars and ${result.motionIDs.length} motions (${result.totalBytes} bytes)\n`,
  );
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  runCommandLine().catch((error) => {
    process.stderr.write(`${errorMessage(error)}\n`);
    process.exitCode = 1;
  });
}
