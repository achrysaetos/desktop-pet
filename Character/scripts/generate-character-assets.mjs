import { mkdir, readFile, writeFile } from "node:fs/promises";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import {
  copyManifestAssets,
  loadValidatedManifest,
  renderShellInventory,
  renderXcodeInputs,
  renderXcodeOutputs,
} from "./character-assets.mjs";

const defaultRoot = fileURLToPath(new URL("../", import.meta.url));
const { check, copyDestination, root } = parseArguments(process.argv.slice(2));
const manifest = await loadValidatedManifest({
  manifestPath: join(root, "motion-manifest.json"),
  publicRoot: join(root, "public"),
});

if (copyDestination !== undefined) {
  await copyManifestAssets({
    manifest,
    publicRoot: join(root, "public"),
    destinationRoot: resolve(copyDestination),
  });
} else {
  const generatedFiles = new Map([
    [join(root, "scripts/generated-character-assets.sh"), renderShellInventory(manifest)],
    [join(root, "XcodeCharacterInputs.xcfilelist"), renderXcodeInputs(manifest)],
    [join(root, "XcodeCharacterOutputs.xcfilelist"), renderXcodeOutputs(manifest)],
  ]);
  if (check) {
    const stale = [];
    for (const [path, expected] of generatedFiles) {
      const actual = await readFile(path, "utf8").catch(() => "");
      if (actual !== expected) stale.push(path);
    }
    if (stale.length > 0) {
      console.error("Generated character asset inventory is stale.");
      process.exitCode = 1;
    }
  } else {
    for (const [path, content] of generatedFiles) {
      await mkdir(dirname(path), { recursive: true });
      await writeFile(path, content);
    }
  }
}

function parseArguments(args) {
  let check = false;
  let copyDestination;
  let root = defaultRoot;
  for (let index = 0; index < args.length; index += 1) {
    const argument = args[index];
    if (argument === "--check") {
      check = true;
    } else if (argument === "--copy" && args[index + 1] !== undefined) {
      copyDestination = args[index += 1];
    } else if (argument === "--root" && args[index + 1] !== undefined) {
      root = resolve(args[index += 1]);
    } else {
      throw new Error(`Unknown or incomplete argument: ${argument}`);
    }
  }
  if (check && copyDestination !== undefined) {
    throw new Error("--check and --copy cannot be combined");
  }
  return { check, copyDestination, root };
}
