# Embedded Character Resources Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Package the local VRM renderer in every normal Xcode build without allowing Xcode build scripts to read Node dependencies.

**Architecture:** Vite produces three deterministic, checked-in browser artifacts with stable names. A sandboxed filesystem-only Xcode phase copies those files and the eight existing VRM/VRMA assets into an exact `Contents/Resources/Character` inventory; npm separately verifies generated-artifact freshness.

**Tech Stack:** TypeScript 6, Vite 8, Vitest 4, Node.js built-ins, Bash, Xcode project build phases.

## Global Constraints

- Keep `ENABLE_USER_SCRIPT_SANDBOXING = YES` in Debug and Release.
- Xcode must not execute Node, npm, TypeScript, Vite, `npx`, or a network command.
- The embedded tracked output is exactly `production.html`, `assets/character.js`, and `assets/production.css`.
- Reuse the two models and six motions under `Character/public`; do not duplicate them in the repository.
- The final app inventory is exactly 11 files and contains no ignored or incidental source files.
- Preserve the development entry, the full hashed production build, CSP, relative URLs, and runtime protocol.

---

### Task 1: Deterministic embedded renderer artifacts

**Files:**
- Create: `Character/vite.embedded.config.ts`
- Create: `Character/scripts/verify-embedded-build.mjs`
- Create: `Character/scripts/verify-embedded-build.test.mjs`
- Create: `Character/scripts/check-embedded-build.mjs`
- Create generated: `Character/Embedded/production.html`
- Create generated: `Character/Embedded/assets/character.js`
- Create generated: `Character/Embedded/assets/production.css`
- Modify: `Character/package.json`
- Modify: `Character/scripts/production-contract.test.mjs`

**Interfaces:**
- Produces: `verifyEmbeddedBuild(outputDirectory: string, referenceDirectory?: string): Promise<{files: 3}>`.
- Produces: npm commands `sync:embedded`, `verify:embedded`, and `check:embedded`.
- Consumes: the existing `production.html`, `src/production.ts`, and pinned local dependencies.

- [ ] **Step 1: Add a failing embedded-build contract test**

Extend `production-contract.test.mjs` to require the three npm commands and a Vite config containing stable filenames, `copyPublicDir: false`, `sourcemap: false`, and `base: "./"`:

```js
expect(packageJson.scripts["sync:embedded"]).toContain("vite.embedded.config.ts");
expect(packageJson.scripts["verify:embedded"]).toContain("verify-embedded-build.mjs");
expect(packageJson.scripts["check:embedded"]).toContain("check-embedded-build.mjs");
const embeddedConfig = await readFile(
  new URL("vite.embedded.config.ts", root),
  "utf8",
).catch(() => "");
expect(embeddedConfig).toContain("copyPublicDir: false");
expect(embeddedConfig).toContain('entryFileNames: "assets/character.js"');
expect(embeddedConfig).toContain('assetFileNames: "assets/[name][extname]"');
```

- [ ] **Step 2: Run the focused test and verify RED**

Run: `cd Character && npm test -- scripts/production-contract.test.mjs`

Expected: FAIL because `sync:embedded` and `vite.embedded.config.ts` do not exist.

- [ ] **Step 3: Add failing verifier behavior tests**

Create fixtures that assert an exact three-file bundle passes and that an extra file, absolute URL, remote URL, source map, symlink, or changed reference artifact fails. Import the module namespace first and assert the desired API so the initial failure is explicit:

```js
it("exports the embedded verifier", async () => {
  const verifier = await import("./verify-embedded-build.mjs").catch(() => ({}));
  expect(verifier.verifyEmbeddedBuild).toBeTypeOf("function");
});
```

- [ ] **Step 4: Run the verifier test and verify RED**

Run: `cd Character && npm test -- scripts/verify-embedded-build.test.mjs`

Expected: FAIL because `verifyEmbeddedBuild` is absent.

- [ ] **Step 5: Implement the embedded config and verifier**

The Vite config must disable public copying and emit only stable browser-code names:

```ts
export default defineConfig({
  base: "./",
  publicDir: false,
  build: {
    assetsInlineLimit: 0,
    copyPublicDir: false,
    emptyOutDir: true,
    outDir: "Embedded",
    sourcemap: false,
    target: "es2022",
    rolldownOptions: {
      input: "production.html",
      output: {
        assetFileNames: "assets/[name][extname]",
        chunkFileNames: "assets/[name].js",
        entryFileNames: "assets/character.js",
      },
    },
  },
});
```

The verifier must recursively reject symlinks, require the exact sorted inventory, reuse the production executable-content security rules, validate relative HTML/CSS URLs, and byte-compare all three files when a reference directory is supplied.

- [ ] **Step 6: Add sync and non-mutating freshness commands**

Use these package-script contracts:

```json
"sync:embedded": "npm run typecheck && vite build --config vite.embedded.config.ts --configLoader native",
"verify:embedded": "node scripts/verify-embedded-build.mjs Embedded",
"check:embedded": "node scripts/check-embedded-build.mjs"
```

`check-embedded-build.mjs` must use `mkdtemp`, execute pinned local `tsc` and Vite with `process.execPath`, verify and compare the temporary build to `Embedded`, and remove the temporary directory in `finally`.

- [ ] **Step 7: Generate and verify the tracked artifacts**

Run: `cd Character && npm run sync:embedded && npm run verify:embedded && npm run check:embedded`

Expected: all commands exit 0; `Embedded` contains exactly three files and the check reports byte-identical output.

- [ ] **Step 8: Run the complete Character suite**

Run: `cd Character && npm test && npm run build && npm run check:production && npm run check:embedded`

Expected: all tests, typecheck, development build, hashed production build, and embedded freshness check pass.

- [ ] **Step 9: Commit the embedded-artifact chunk**

```bash
git add Character/package.json Character/vite.embedded.config.ts Character/scripts/production-contract.test.mjs Character/scripts/verify-embedded-build.mjs Character/scripts/verify-embedded-build.test.mjs Character/scripts/check-embedded-build.mjs Character/Embedded
git diff --cached --check
git commit -m "build: add deterministic embedded character bundle"
```

---

### Task 2: Sandboxed Xcode resource staging

**Files:**
- Modify: `Character/scripts/production-contract.test.mjs`
- Modify: `Character/scripts/build-xcode-resources.sh`
- Modify: `Character/XcodeCharacterInputs.xcfilelist`
- Create: `Character/XcodeCharacterOutputs.xcfilelist`
- Modify: `DesktopPet.xcodeproj/project.pbxproj`

**Interfaces:**
- Consumes: the three `Character/Embedded` files and eight `Character/public` catalog assets from Task 1.
- Produces: exactly 11 files beneath `$(TARGET_BUILD_DIR)/$(UNLOCALIZED_RESOURCES_FOLDER_PATH)/Character`.

- [ ] **Step 1: Replace the old Xcode contract with failing sandbox assertions**

Require the builder and project to satisfy:

```js
expect(builder).not.toMatch(/node_modules|\bnode\b|\bnpm\b|\btsc\b|\bvite\b|curl|wget/i);
expect(inputs).toContain("Character/Embedded/production.html");
expect(inputs).not.toContain("node_modules");
expect(outputs).toContain("Character/assets/character.js");
expect(project).toContain("XcodeCharacterOutputs.xcfilelist");
expect(project).toContain("ENABLE_USER_SCRIPT_SANDBOXING = YES");
```

- [ ] **Step 2: Run the focused contract test and verify RED**

Run: `cd Character && npm test -- scripts/production-contract.test.mjs`

Expected: FAIL because the current builder executes Node/Vite and no output file list exists.

- [ ] **Step 3: Implement a filesystem-only staging script**

The script accepts one destination directory, checks every source file, creates `assets`, `models`, and `motions`, copies only the 11 explicit files, compares every source/destination pair with `cmp -s`, and compares the sorted `find` inventory with the exact expected list. A missing embedded artifact must print `cd Character && npm run sync:embedded`.

- [ ] **Step 4: Declare exact Xcode inputs and outputs**

Replace the existing input list with the staging script, three embedded artifacts, two models, and six motions. Add an output file list containing the four destination directories and every destination file. Change the build phase to:

```text
inputFileListPaths = ("$(SRCROOT)/Character/XcodeCharacterInputs.xcfilelist");
outputFileListPaths = ("$(SRCROOT)/Character/XcodeCharacterOutputs.xcfilelist");
outputPaths = ();
shellScript = "\"${SRCROOT}/Character/scripts/build-xcode-resources.sh\" \"${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/Character\"\n";
```

- [ ] **Step 5: Run the focused contract and shell staging checks**

Run: `cd Character && npm test -- scripts/production-contract.test.mjs`

Run `mktemp -d`, append `/Character` to the returned path, then run `Character/scripts/build-xcode-resources.sh "$destination"` and `find "$destination" -type f | wc -l` as separate commands.

Expected: contract PASS and file count `11`.

- [ ] **Step 6: Build with Xcode user-script sandboxing enabled**

Run: `xcodebuild -project DesktopPet.xcodeproj -scheme DesktopPet -configuration Debug -derivedDataPath /tmp/desktop-pet-embedded-debug build`

Run: `xcodebuild -project DesktopPet.xcodeproj -scheme DesktopPet -configuration Release -derivedDataPath /tmp/desktop-pet-embedded-release build`

Expected: both builds exit 0 without a command-line sandbox override.

- [ ] **Step 7: Verify both app-bundle inventories**

Run the production verifier against each app’s `Contents/Resources/Character` directory.

Expected: `Verified production character bundle: 2 models, 6 motions, 11 files.` for Debug and Release, and `test -f .../Character/production.html` exits 0.

- [ ] **Step 8: Commit the Xcode staging chunk**

```bash
git add Character/scripts/production-contract.test.mjs Character/scripts/build-xcode-resources.sh Character/XcodeCharacterInputs.xcfilelist Character/XcodeCharacterOutputs.xcfilelist DesktopPet.xcodeproj/project.pbxproj
git diff --cached --check
git commit -m "fix: package character resources in sandboxed builds"
```

---

### Task 3: Workflow documentation and final regression gate

**Files:**
- Modify: `Character/README.md`
- Modify: `docs/superpowers/plans/2026-07-16-vrm-desktop-character.md`

**Interfaces:**
- Consumes: `npm run sync:embedded`, `npm run check:embedded`, and the filesystem-only Xcode staging phase.
- Produces: the documented renderer-edit and native-build workflows.

- [ ] **Step 1: Update the developer workflow**

Document that renderer source changes require `cd Character && npm run sync:embedded`, routine verification uses `npm run check:embedded`, and normal Xcode builds require neither Node nor installed `node_modules`. Remove the obsolete statement that Xcode invokes TypeScript/Vite.

- [ ] **Step 2: Amend the original implementation plan’s resource-pipeline note**

Record that empirical Xcode sandbox behavior required checked-in stable browser-code artifacts and exact native staging while preserving the original sandbox, offline, and inventory guarantees.

- [ ] **Step 3: Run final verification**

Run:

Run `npm test`, `npm run build`, `npm run check:production`, and `npm run check:embedded` as separate commands from `Character`. Then run:

```bash
xcodebuild -project DesktopPet.xcodeproj -scheme DesktopPet -configuration Debug -derivedDataPath /tmp/desktop-pet-embedded-final build
xcodebuild test -project DesktopPet.xcodeproj -scheme DesktopPet -destination 'platform=macOS' -derivedDataPath /tmp/desktop-pet-embedded-tests
git diff --check
```

Expected: all Character tests and builds pass; the sandboxed app build passes; all Swift tests pass; no whitespace errors exist.

- [ ] **Step 4: Commit the documentation chunk**

```bash
git add Character/README.md docs/superpowers/plans/2026-07-16-vrm-desktop-character.md
git diff --cached --check
git commit -m "docs: explain embedded character workflow"
```

- [ ] **Step 5: Push the branch update**

Run: `git push origin codex/vrm-desktop-character`

Expected: pull request #3 updates with the three implementation commits and this plan.
