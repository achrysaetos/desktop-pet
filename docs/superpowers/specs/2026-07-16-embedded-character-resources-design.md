# Embedded Character Resources Design

## Context

The character window falls back to “Character unavailable” because the built app does not contain `Contents/Resources/Character/production.html`. The current Xcode Run Script phase tries to execute TypeScript and Vite from `Character/node_modules` while user-script sandboxing is enabled. Xcode treats the declared `node_modules` directory as one literal input rather than granting recursive access, so Node cannot read its own packages. An ignored `Character/public/.DS_Store` file also enters Vite output and is correctly rejected by the production verifier.

This is a build-boundary defect. The native fallback and renderer recovery behavior are working as designed; the renderer is never packaged and therefore never starts.

## Goals

- Make a normal clean Xcode build contain a complete local character renderer.
- Keep Xcode user-script sandboxing enabled.
- Remove Node and `node_modules` from the Xcode build boundary.
- Preserve deterministic, offline renderer generation and verification.
- Store only the small generated HTML, CSS, and JavaScript artifacts; do not duplicate the VRM or VRMA assets in the repository.
- Prevent ignored or incidental files such as `.DS_Store` from entering the app bundle.
- Preserve the existing development preview and full production web build.

## Non-goals

- Change the Swift-to-renderer protocol, runtime recovery, behavior selection, models, or animations.
- Load remote resources or build the renderer at application runtime.
- Weaken the production bundle inventory or security checks.
- Introduce a package manager, build daemon, Xcode plugin, or network operation into the native build.

## Approaches Considered

### Selected: checked-in embedded code with explicit native staging

Generate stable `production.html`, `assets/character.js`, and `assets/production.css` files under a dedicated embedded-artifact directory. Xcode copies those three files and the existing two models and six motions explicitly into `Contents/Resources/Character`. Generation and freshness verification remain npm tasks, outside Xcode.

This keeps the native build small and deterministic, retains user-script sandboxing, adds less than one megabyte of generated source-controlled output, and avoids duplicating the approximately 33 MB asset set.

### Rejected: disable user-script sandboxing

This is the smallest local workaround, but it expands build-script access to the whole checkout and contradicts the intended build security boundary.

### Rejected: enumerate all `node_modules` files as Xcode inputs

The current installation contains more than 3,000 files. A generated dependency manifest would be noisy, architecture-dependent, brittle across npm changes, and would make the Xcode build depend on a complete JavaScript toolchain merely to package already deterministic browser code.

## Architecture

### Embedded web artifacts

A dedicated Vite configuration builds only three stable files:

- `Embedded/production.html`
- `Embedded/assets/character.js`
- `Embedded/assets/production.css`

It uses `base: "./"`, disables public-directory copying and source maps, retains the production CSP, and uses stable filenames. Models and motions remain in `Character/public` and are not copied into `Embedded`.

The existing development entry remains unchanged. The existing production configuration remains responsible for the standalone full bundle used by production preview and verification.

### Generation and freshness verification

An npm sync command type-checks the source and regenerates `Embedded`. A separate check command builds into a temporary directory, verifies its exact three-file inventory and security properties, byte-compares it with the checked-in `Embedded` directory, and removes the temporary output.

This makes source/artifact drift a test failure without modifying tracked files during routine verification. Generated artifacts contain no source maps, tests, TypeScript, development HTML, remote URLs, or localhost references.

### Xcode resource staging

The Xcode character phase becomes a small filesystem-only copy step. Its input file list names exactly:

- the three embedded web artifacts;
- the two existing VRM models;
- the six existing VRMA motions;
- the staging script.

Its output file list names the `Character` resource directories and every expected destination file. The phase does not invoke Node, npm, TypeScript, Vite, or a network tool. It creates the required directories and copies only the declared files, so `.DS_Store` and other incidental source files cannot enter the bundle.

The staging script validates the final relative inventory and byte-compares every copied file with its source. Any missing, extra, or changed file fails the build before signing.

## Data Flow

1. A developer changes renderer TypeScript or CSS.
2. The embedded sync command type-checks and regenerates the three tracked web artifacts.
3. The freshness check independently rebuilds and compares those artifacts.
4. Xcode observes the explicit tracked inputs and copies the three artifacts plus eight existing assets.
5. `CharacterWebViewHost` finds `Character/production.html` in `Bundle.main` and begins its existing handshake and recovery flow.

No application state, user content, or network data is introduced into this build path.

## Failure Handling

- Missing embedded artifacts fail the Xcode phase with a direct regeneration command.
- Stale embedded artifacts fail the npm freshness check.
- Missing models or motions fail both the input dependency check and staging script.
- Unexpected staged files fail the exact inventory check.
- Byte mismatches fail before the app is signed.
- Runtime load or WebGL failures continue to use the existing native fallback and retry behavior.

## Testing

- Contract tests assert that Xcode no longer reads `node_modules`, keeps user-script sandboxing enabled, declares exact source and destination files, and invokes no Node or network command.
- Embedded verifier tests cover exact inventory, relative URLs, CSP retention, forbidden development artifacts, remote URLs, and source/artifact drift.
- Existing Character tests, type-check, development build, and full production build continue to pass.
- A clean sandboxed Xcode Debug and Release build must succeed.
- The resulting app bundle must contain exactly one HTML file, one JavaScript file, one CSS file, two models, and six motions under `Contents/Resources/Character`.
- Launch acceptance requires the native fallback to be replaced only after the existing renderer handshake and initial snapshot synchronization.

## Acceptance Criteria

- A fresh developer checkout needs Node only when changing or verifying renderer source, not when building unchanged native application code.
- A normal Xcode build performs no package installation and no network access.
- `Bundle.main` resolves `Character/production.html` in both Debug and Release products.
- The checked-in generated payload remains small and the VRM/VRMA assets are not duplicated.
- The original “Character unavailable” packaging failure has an automated regression test.
