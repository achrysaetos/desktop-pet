import { createHash, randomUUID } from "node:crypto";
import { spawnSync } from "node:child_process";
import { readFile, rename, unlink, writeFile } from "node:fs/promises";
import { basename, dirname, join } from "node:path";

const pageImport =
  'import { createVoiceRuntime } from "./voice-runtime.mjs";\n';
const pageImportLine = pageImport.trimEnd();
const usage =
  "Usage: generate-voice-html.mjs "
  + "--runtime <voice-runtime.mjs> "
  + "--page <voice-page.mjs> "
  + "--output <voice.html> [--check]";

function parseArguments(argumentsToParse) {
  const options = { check: false };
  for (let index = 0; index < argumentsToParse.length; index += 1) {
    const argument = argumentsToParse[index];
    if (argument === "--check") {
      options.check = true;
      continue;
    }
    if (!["--runtime", "--page", "--output"].includes(argument)) {
      throw new Error(usage);
    }
    const value = argumentsToParse[index + 1];
    if (!value || value.startsWith("--")) {
      throw new Error(usage);
    }
    const key = argument.slice(2);
    if (options[key] !== undefined) {
      throw new Error(usage);
    }
    options[key] = value;
    index += 1;
  }
  if (!options.runtime || !options.page || !options.output) {
    throw new Error(usage);
  }
  return options;
}

function makeInlineModule(runtimeSource, pageSource) {
  if (runtimeSource.includes("\r") || pageSource.includes("\r")) {
    throw new Error("Voice module inputs must use LF-only source.");
  }
  if (!pageSource.startsWith(pageImport)) {
    throw new Error("voice-page.mjs must import the runtime on its first line.");
  }
  const pageLines = pageSource.split(/\r?\n/);
  if (pageLines.filter((line) => line === pageImportLine).length !== 1) {
    throw new Error(
      "voice-page.mjs must contain exactly one runtime import declaration.",
    );
  }
  const runtimeBody = runtimeSource.trimEnd();
  const pageBody = pageSource.slice(pageImport.length).trim();
  const moduleSource = `${runtimeBody}\n\n${pageBody}\n`;
  if (/<\/script/i.test(moduleSource)) {
    throw new Error(
      "Raw HTML script-end sentinel is forbidden; "
      + "escape the slash or split the token in source.",
    );
  }
  return moduleSource;
}

function validateInlineModule(moduleSource) {
  const validation = spawnSync(
    process.execPath,
    ["--check", "--input-type=module", "-"],
    {
      encoding: "utf8",
      input: moduleSource,
    },
  );
  if (validation.error) {
    throw new Error(
      "Unable to validate generated voice module syntax.",
      { cause: validation.error },
    );
  }
  if (
    validation.status !== 0
    || validation.signal !== null
    || validation.stdout.length !== 0
    || validation.stderr.length !== 0
  ) {
    throw new Error("Generated voice module has invalid syntax.");
  }
}

function makeVoiceHTML(runtimeSource, pageSource) {
  const moduleSource = makeInlineModule(runtimeSource, pageSource);
  validateInlineModule(moduleSource);
  const hash = createHash("sha256")
    .update(moduleSource, "utf8")
    .digest("base64");
  return `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta http-equiv="Content-Security-Policy"
        content="default-src 'none'; script-src 'sha256-${hash}'; media-src 'self' blob:; connect-src 'none'; img-src 'none'; style-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'">
  <title>Desktop Pet Voice Media</title>
</head>
<body>
  <audio id="remote-audio" autoplay></audio>
  <script type="module">${moduleSource}</script>
</body>
</html>
`;
}

const options = parseArguments(process.argv.slice(2));
const [runtimeSource, pageSource] = await Promise.all([
  readFile(options.runtime, "utf8"),
  readFile(options.page, "utf8"),
]);
const generatedHTML = makeVoiceHTML(runtimeSource, pageSource);
const generatedBytes = Buffer.from(generatedHTML, "utf8");

if (options.check) {
  let existingBytes;
  try {
    existingBytes = await readFile(options.output);
  } catch {
    existingBytes = undefined;
  }
  if (!existingBytes?.equals(generatedBytes)) {
    console.error(
      `${options.output} is stale. Run the generator without --check.`,
    );
    process.exitCode = 1;
  }
} else {
  const temporaryOutput = join(
    dirname(options.output),
    `.${basename(options.output)}.${process.pid}.${randomUUID()}.tmp`,
  );
  try {
    await writeFile(temporaryOutput, generatedBytes, { flag: "wx" });
    await rename(temporaryOutput, options.output);
  } finally {
    try {
      await unlink(temporaryOutput);
    } catch (cleanupError) {
      if (cleanupError?.code !== "ENOENT") {
        throw cleanupError;
      }
    }
  }
}
