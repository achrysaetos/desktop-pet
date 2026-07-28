import { createHash } from "node:crypto";
import { readFileSync, readdirSync, writeFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import path from "node:path";

const scriptDirectory = path.dirname(fileURLToPath(import.meta.url));
const voiceDirectory = path.resolve(scriptDirectory, "..", "Voice");
const runtimeURL = path.join(voiceDirectory, "voice-runtime.mjs");
const pageURL = path.join(voiceDirectory, "voice-page.mjs");
const htmlURL = path.join(voiceDirectory, "voice.html");
const runtimeExport = "export function createVoiceRuntime";
const pageImport =
  'import { createVoiceRuntime } from "./voice-runtime.mjs";\n';
const expectedInventory = [
  "voice-page.mjs",
  "voice-runtime.mjs",
  "voice.html",
];

function replaceExactlyOnce(source, needle, replacement, label) {
  const pieces = source.split(needle);
  if (pieces.length !== 2) {
    throw new Error(`${label} must occur exactly once.`);
  }
  return pieces.join(replacement);
}

function makeInlineModule() {
  const inventory = readdirSync(voiceDirectory).sort();
  if (
    inventory.length !== expectedInventory.length
    || inventory.some((name, index) => name !== expectedInventory[index])
  ) {
    throw new Error(
      `Voice resource inventory must be exactly: ${expectedInventory.join(", ")}.`,
    );
  }
  const runtimeSource = readFileSync(runtimeURL, "utf8");
  const pageSource = readFileSync(pageURL, "utf8");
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

  if (/^\s*(?:import|export)\s/m.test(moduleSource)) {
    throw new Error("The generated inline module must not fetch modules.");
  }
  if (/<\/script/i.test(moduleSource)) {
    throw new Error("Voice module source cannot contain a script end tag.");
  }
  return moduleSource;
}

function makeVoiceHTML() {
  const moduleSource = makeInlineModule();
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
const generatedHTML = makeVoiceHTML();

if (mode === "--write") {
  writeFileSync(htmlURL, generatedHTML, "utf8");
} else if (mode === "--check") {
  const committedHTML = readFileSync(htmlURL, "utf8");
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
