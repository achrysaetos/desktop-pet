# Character renderer proof of concept

This directory is a standalone Vite + TypeScript harness for the repository's
existing VRM 1.0 avatars and VRMA 1.0 motions. It is intentionally separate
from the macOS target.

## Run

Use Node.js 20.19 or newer (Node.js 22.12 or newer is also supported).

```sh
npm ci
npm run dev
```

Vite prints the local URL, normally `http://localhost:5173/`. The page starts
with the female avatar playing `standing_idle`. The other five buttons are
one-shots and return to Standing Idle when finished.

## Verify

```sh
npm test
npm run build
# Run the complete renderer gate, including production and embedded artifacts:
npm run check
```

The production-only gate is also available separately:

```sh
npm run check:production
```

After changing renderer TypeScript, HTML, CSS, or build configuration, regenerate
the tracked browser artifacts and review their diff:

```sh
npm run sync:embedded
npm run check:embedded
```

`sync:embedded` uses the repository's pinned TypeScript and Vite dependencies.
If `node_modules` is absent, bootstrap it explicitly with
`cd Character && npm ci`. `check:embedded` performs a clean temporary build and
requires it to be byte-identical to the three tracked files under `Embedded/`.
The complete `npm run check` command includes this freshness check.

Normal macOS Xcode builds do not require Node.js or `node_modules`. The sandboxed
resource phase performs filesystem-only staging of the three reviewed
`Embedded/` files plus the two models and six motions. Its exact input and
output file lists prevent dependency directories, development files, or other
incidental content from entering the application bundle. Xcode never runs
`npm`, `npx`, TypeScript, Vite, or a network operation.

Manual smoke test:

1. Confirm the canvas is transparent and the full female avatar is visible.
2. Select the male avatar and confirm it replaces the female avatar without a
   page reload.
3. Play every motion button. Confirm each one-shot returns to Standing Idle.
4. Rapidly alternate avatar selections and motion buttons. Confirm transitions
   do not snap, old avatars never appear late, and only the latest queued motion
   starts after a crossfade.
5. In the browser network panel, filter for `.vrma`. Confirm each of the six
   files is fetched once during the page lifetime, including after avatar
   switches.

The files under `public/models/` and `public/motions/` are immutable inputs.
The build copies them to generated `dist/` output without modifying them.

## Production motion policy

The desktop integration keeps motion selection declarative. `standing_idle.vrma`
is the temporary focused/thinking presentation because no dedicated focused
VRMA is available yet. Replacing that placeholder must require only a catalog
change. `talking.vrma` is used as a persistent speech loop only after a manual
seam review; if it does not loop cleanly, production uses standing idle with
bounded procedural vowel expressions.

Production resources are generated from the tracked sources and committed under
`Embedded/` for deterministic native packaging. Generated `dist/`,
`node_modules`, TypeScript sources, tests, source maps, development controls,
and remote references in executable HTML, JavaScript, or CSS are not shipped in
the macOS application bundle. The byte-identical VRM files retain inert
license/source URLs in binary metadata; the production CSP and WebKit file-read
scope prevent those strings from becoming network access.

To replace a motion, update the declarative catalog path/role, its catalog
tests, and the expected production asset inventory. Do not add asset-specific
branches to the behavior director. A persistent motion must also pass a manual
loop-seam review before its catalog entry is marked persistent-suitable.

Renderer failure is intentionally nonfatal to the desktop app. The native
status menu exposes **Retry Character** after fallback while the Codex session,
panel, and pending requests continue operating. For a build-time failure, run
`npm run check` first. If an embedded freshness check fails, run
`npm run sync:embedded`, inspect the generated diff, and run the check again. A
missing dependency affects renderer development only; use the explicit
bootstrap command above. It does not prevent a normal Xcode build from staging
the already-reviewed embedded renderer.
