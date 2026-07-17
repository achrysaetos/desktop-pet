import { copyFile, lstat, mkdir, readFile, realpath } from "node:fs/promises";
import { dirname, isAbsolute, relative, resolve } from "node:path";
import { pathToFileURL } from "node:url";

export async function stageManifestAssets({ manifestPath, assetsRoot, outputRoot }) {
  const manifest = JSON.parse(await readFile(manifestPath, "utf8"));
  if (!Array.isArray(manifest.avatars) || !Array.isArray(manifest.motions)) {
    throw new Error("Production manifest must contain avatar and motion arrays");
  }

  const canonicalAssetsRoot = await realpath(assetsRoot);
  await mkdir(outputRoot, { recursive: true });
  const canonicalOutputRoot = await realpath(outputRoot);
  const destinations = new Set();

  for (const entry of [...manifest.avatars, ...manifest.motions]) {
    if (entry === null || typeof entry !== "object" || typeof entry.file !== "string") {
      throw new Error("Every production asset must declare a file");
    }
    const source = await containedRegularFile(canonicalAssetsRoot, entry.file);
    const destination = containedPath(canonicalOutputRoot, entry.file, "output root");
    if (destinations.has(destination)) {
      throw new Error(`Production manifest repeats destination ${entry.file}`);
    }
    destinations.add(destination);
    await mkdir(dirname(destination), { recursive: true });
    await copyFile(source, destination);
  }
}

async function containedRegularFile(root, file) {
  const candidate = containedPath(root, file, "asset root");
  const information = await lstat(candidate);
  if (information.isSymbolicLink() || !information.isFile()) {
    throw new Error(`${file} must be a regular, non-symbolic file`);
  }
  const canonicalCandidate = await realpath(candidate);
  assertContained(root, canonicalCandidate, "asset root");
  return canonicalCandidate;
}

function containedPath(root, file, label) {
  if (file.length === 0 || isAbsolute(file)) {
    throw new Error(`Asset file must remain inside the ${label}`);
  }
  const candidate = resolve(root, file);
  assertContained(root, candidate, label);
  return candidate;
}

function assertContained(root, candidate, label) {
  const pathFromRoot = relative(root, candidate);
  if (pathFromRoot.startsWith("..") || isAbsolute(pathFromRoot)) {
    throw new Error(`Asset file must remain inside the ${label}`);
  }
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const values = Object.fromEntries(
    process.argv.slice(2).map((argument) => {
      const separator = argument.indexOf("=");
      if (separator < 1) {
        throw new Error(`Invalid argument: ${argument}`);
      }
      return [argument.slice(0, separator), argument.slice(separator + 1)];
    }),
  );
  try {
    await stageManifestAssets({
      manifestPath: values["--manifest"],
      assetsRoot: values["--root"],
      outputRoot: values["--output"],
    });
  } catch (error) {
    process.stderr.write(`${error instanceof Error ? error.message : String(error)}\n`);
    process.exitCode = 1;
  }
}
