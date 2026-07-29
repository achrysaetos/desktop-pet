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

function startsScriptEnd(source, index) {
  return source.slice(index, index + 8).toLowerCase() === "</script";
}

function escapeInlineScriptEnds(source) {
  let escaped = "";
  let index = 0;
  let canStartRegularExpression = true;

  function appendScriptEndEscape() {
    escaped += "<\\/";
    index += 2;
  }

  function appendQuotedString(quote) {
    escaped += quote;
    index += 1;
    while (index < source.length) {
      if (startsScriptEnd(source, index)) {
        appendScriptEndEscape();
        continue;
      }
      const character = source[index];
      escaped += character;
      index += 1;
      if (character === "\\") {
        if (index < source.length) {
          escaped += source[index];
          index += 1;
        }
      } else if (character === quote) {
        return;
      }
    }
  }

  function appendComment(lineComment) {
    const terminator = lineComment ? "\n" : "*/";
    while (index < source.length) {
      if (startsScriptEnd(source, index)) {
        appendScriptEndEscape();
        continue;
      }
      if (source.startsWith(terminator, index)) {
        escaped += terminator;
        index += terminator.length;
        return;
      }
      escaped += source[index];
      index += 1;
    }
  }

  function appendTemplate() {
    escaped += "`";
    index += 1;
    while (index < source.length) {
      if (startsScriptEnd(source, index)) {
        throw new Error(
          "Raw </script sequences in template literals are ambiguous.",
        );
      }
      const character = source[index];
      escaped += character;
      index += 1;
      if (character === "\\") {
        if (index < source.length) {
          escaped += source[index];
          index += 1;
        }
      } else if (character === "`") {
        return;
      }
    }
  }

  function appendRegularExpression() {
    let inCharacterClass = false;
    escaped += "/";
    index += 1;
    while (index < source.length) {
      if (startsScriptEnd(source, index)) {
        throw new Error(
          "Raw </script sequences in executable code are ambiguous.",
        );
      }
      const character = source[index];
      escaped += character;
      index += 1;
      if (character === "\\") {
        if (index < source.length) {
          escaped += source[index];
          index += 1;
        }
      } else if (character === "[") {
        inCharacterClass = true;
      } else if (character === "]") {
        inCharacterClass = false;
      } else if (character === "/" && !inCharacterClass) {
        while (/[a-z]/i.test(source[index] ?? "")) {
          escaped += source[index];
          index += 1;
        }
        return;
      }
    }
  }

  while (index < source.length) {
    if (startsScriptEnd(source, index)) {
      throw new Error(
        "Raw </script sequences in executable code are ambiguous.",
      );
    }

    const character = source[index];
    if (character === "'" || character === '"') {
      appendQuotedString(character);
      canStartRegularExpression = false;
      continue;
    }
    if (character === "`") {
      appendTemplate();
      canStartRegularExpression = false;
      continue;
    }
    if (character === "/" && source[index + 1] === "/") {
      escaped += "//";
      index += 2;
      appendComment(true);
      continue;
    }
    if (character === "/" && source[index + 1] === "*") {
      escaped += "/*";
      index += 2;
      appendComment(false);
      continue;
    }
    if (character === "/" && canStartRegularExpression) {
      appendRegularExpression();
      canStartRegularExpression = false;
      continue;
    }
    if (/[A-Za-z_$]/.test(character)) {
      const start = index;
      index += 1;
      while (/[A-Za-z0-9_$]/.test(source[index] ?? "")) {
        index += 1;
      }
      const word = source.slice(start, index);
      escaped += word;
      canStartRegularExpression = new Set([
        "await",
        "case",
        "delete",
        "do",
        "else",
        "in",
        "instanceof",
        "new",
        "return",
        "throw",
        "typeof",
        "void",
        "yield",
      ]).has(word);
      continue;
    }
    if (/[0-9]/.test(character)) {
      const start = index;
      index += 1;
      while (/[0-9A-Fa-f_xXob.eE+-]/.test(source[index] ?? "")) {
        index += 1;
      }
      escaped += source.slice(start, index);
      canStartRegularExpression = false;
      continue;
    }

    escaped += character;
    index += 1;
    if (/[)\]}]/.test(character)) {
      canStartRegularExpression = false;
    } else if (!/\s/.test(character) && character !== ".") {
      canStartRegularExpression = true;
    }
  }
  return escaped;
}

function makeInlineModule(runtimeSource, pageSource) {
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
  return escapeInlineScriptEnds(
    `${runtimeBody}\n\n${pageBody}\n`,
  );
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
  } catch (error) {
    try {
      await unlink(temporaryOutput);
    } catch (cleanupError) {
      if (cleanupError?.code !== "ENOENT") {
        throw new AggregateError(
          [error, cleanupError],
          `Failed to publish ${options.output} and clean up its temporary file.`,
        );
      }
    }
    throw error;
  }
}
