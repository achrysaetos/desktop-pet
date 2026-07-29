import { createHash } from "node:crypto";
import { readFile, writeFile } from "node:fs/promises";

const runtimeExport = "export function createVoiceRuntime";
const pageImport =
  'import { createVoiceRuntime } from "./voice-runtime.mjs";\n';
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

function replaceExactlyOnce(source, needle, replacement, label) {
  const pieces = source.split(needle);
  if (pieces.length !== 2) {
    throw new Error(`${label} must occur exactly once.`);
  }
  return pieces.join(replacement);
}

function makeInlineModule(runtimeSource, pageSource) {
  if (!pageSource.startsWith(pageImport)) {
    throw new Error("voice-page.mjs must import the runtime on its first line.");
  }
  const runtimeBody = replaceExactlyOnce(
    runtimeSource,
    runtimeExport,
    "function createVoiceRuntime",
    "The createVoiceRuntime export",
  ).trimEnd();
  const pageBody = pageSource.slice(pageImport.length).trim();
  return `${runtimeBody}\n\n${pageBody}\n`.replace(
    /<(?=\/script)/gi,
    "<\\",
  );
}

function makeVoiceHTML(runtimeSource, pageSource) {
  const moduleSource = makeInlineModule(runtimeSource, pageSource);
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

if (options.check) {
  const generatedBytes = Buffer.from(generatedHTML, "utf8");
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
  await writeFile(options.output, generatedHTML, "utf8");
}
