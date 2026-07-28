import { createHash } from "node:crypto";
import {
  closeSync,
  constants,
  fstatSync,
  lstatSync,
  openSync,
  readFileSync,
  readdirSync,
  realpathSync,
  renameSync,
  unlinkSync,
  writeFileSync,
} from "node:fs";
import { fileURLToPath } from "node:url";
import path from "node:path";

const scriptDirectory = path.dirname(fileURLToPath(import.meta.url));
const voiceDirectory = path.resolve(scriptDirectory, "..", "Voice");
const runtimeExport = "export function createVoiceRuntime";
const pageImport =
  'import { createVoiceRuntime } from "./voice-runtime.mjs";\n';
const expectedInventory = [
  "voice-page.mjs",
  "voice-runtime.mjs",
  "voice.html",
];

function validatedVoiceResources() {
  const directoryStat = lstatSync(voiceDirectory);
  if (directoryStat.isSymbolicLink() || !directoryStat.isDirectory()) {
    throw new Error("Voice resource directory must be a nonsymlink directory.");
  }
  const resolvedDirectory = realpathSync(voiceDirectory);
  const inventory = readdirSync(resolvedDirectory).sort();
  if (
    inventory.length !== expectedInventory.length
    || inventory.some((name, index) => name !== expectedInventory[index])
  ) {
    throw new Error(
      `Voice resource inventory must be exactly: ${expectedInventory.join(", ")}.`,
    );
  }

  const resources = new Map();
  for (const name of expectedInventory) {
    const resourceURL = path.join(resolvedDirectory, name);
    const resourceStat = lstatSync(resourceURL);
    if (resourceStat.isSymbolicLink() || !resourceStat.isFile()) {
      throw new Error(`${name} must be a nonsymlink regular file.`);
    }
    const resolvedResource = realpathSync(resourceURL);
    if (path.dirname(resolvedResource) !== resolvedDirectory) {
      throw new Error(`${name} must resolve inside the Voice directory.`);
    }
    resources.set(name, resourceURL);
  }
  return { directory: resolvedDirectory, resources };
}

function readRegularFileNoFollow(resourceURL, name) {
  const descriptor = openSync(
    resourceURL,
    constants.O_RDONLY | constants.O_NOFOLLOW,
  );
  try {
    if (!fstatSync(descriptor).isFile()) {
      throw new Error(`${name} must remain a regular file while reading.`);
    }
    return readFileSync(descriptor, "utf8");
  } finally {
    closeSync(descriptor);
  }
}

function replaceHTMLAtomically(directory, htmlURL, generatedHTML) {
  const temporaryURL = path.join(
    directory,
    `.voice.html.${process.pid}.tmp`,
  );
  let descriptor;
  try {
    descriptor = openSync(
      temporaryURL,
      constants.O_CREAT
        | constants.O_EXCL
        | constants.O_WRONLY
        | constants.O_NOFOLLOW,
      0o644,
    );
    writeFileSync(descriptor, generatedHTML, "utf8");
    closeSync(descriptor);
    descriptor = undefined;
    renameSync(temporaryURL, htmlURL);
  } catch (error) {
    if (descriptor !== undefined) {
      closeSync(descriptor);
    }
    try {
      unlinkSync(temporaryURL);
    } catch {}
    throw error;
  }
}

function replaceExactlyOnce(source, needle, replacement, label) {
  const pieces = source.split(needle);
  if (pieces.length !== 2) {
    throw new Error(`${label} must occur exactly once.`);
  }
  return pieces.join(replacement);
}

function makeInlineModule(resources) {
  const runtimeSource = readRegularFileNoFollow(
    resources.get("voice-runtime.mjs"),
    "voice-runtime.mjs",
  );
  const pageSource = readRegularFileNoFollow(
    resources.get("voice-page.mjs"),
    "voice-page.mjs",
  );
  if (runtimeSource.includes("\r") || pageSource.includes("\r")) {
    throw new Error("Voice module sources must use LF line endings.");
  }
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
  const moduleSource = `${runtimeBody}\n\n${pageBody}\n`;

  if (/\b(?:import|export)\b/.test(moduleSource)) {
    throw new Error("The generated inline module must not fetch modules.");
  }
  if (/<\/script/i.test(moduleSource)) {
    throw new Error("Voice module source cannot contain a script end tag.");
  }
  return moduleSource;
}

function makeVoiceHTML(resources) {
  const moduleSource = makeInlineModule(resources);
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

const mode = process.argv[2] ?? "--check";
const validated = validatedVoiceResources();
const generatedHTML = makeVoiceHTML(validated.resources);
const htmlURL = validated.resources.get("voice.html");

if (mode === "--write") {
  replaceHTMLAtomically(validated.directory, htmlURL, generatedHTML);
} else if (mode === "--check") {
  const committedHTML = readRegularFileNoFollow(htmlURL, "voice.html");
  if (committedHTML !== generatedHTML) {
    console.error(
      "VoiceResources/Voice/voice.html is stale. "
        + "Run `node VoiceResources/scripts/generate-voice-html.mjs --write`.",
    );
    process.exitCode = 1;
  }
} else {
  throw new Error("Usage: generate-voice-html.mjs [--check|--write]");
}
