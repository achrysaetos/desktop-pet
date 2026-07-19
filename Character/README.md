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

Vite prints the local URL, normally `http://localhost:5173/`. The development
page starts with the female avatar and builds its audition controls from the
complete motion manifest. Each button shows its role, preload tier,
availability, and premise. This page may explicitly audition quarantined clips
for curation; production selection excludes them and the production page exposes
no audition controls.

## Verify

```sh
npm test
npm run build
# Run the complete renderer gate, including production and embedded artifacts:
npm run check
```

The production-only gate is also available separately:

```sh
npm run validate:motions
npm run check:production
```

`validate:motions` parses all 52 manifest-listed VRMAs, requires exactly one
finite, nonempty VRM animation in each, and applies the physical policies below.
It then retargets every nonquarantined motion through the same clip factory used
at runtime for both avatars. `check:production` runs this gate before building or
copying production assets.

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
`Embedded/` files plus the two models and 52 manifest-listed motions. Its exact input and
output file lists prevent dependency directories, development files, or other
incidental content from entering the application bundle. Xcode never runs
`npm`, `npx`, TypeScript, Vite, or a network operation.

Manual smoke test:

1. Confirm the canvas is transparent and the full female avatar is visible.
2. Select the male avatar and confirm it replaces the female avatar without a
   page reload.
3. Play every motion button. Confirm each one-shot returns to its persistent
   idle and any failed optional clip reports `unavailable` without claiming to
   be active.
4. Rapidly alternate avatar selections and motion buttons. Confirm transitions
   do not snap, old avatars never appear late, and only the latest queued motion
   starts after a crossfade.
5. In the browser network panel, filter for `.vrma`. Confirm each requested
   file is fetched at most once during the page lifetime, including after avatar
   switches.

## Motion curation workflow

Before changing an enabled motion's autonomous eligibility, audition it on both
the female and male avatars. Review full-body framing, root drift, loop seam,
fade-in and fade-out quality, gaze and expression compatibility, and whether
the declared premise remains coherent without a prop. Repeatable idles require
special attention to the loop boundary; one-shots and dances must settle without
a snap.

The automated physical gate applies global, asset-name-independent limits:

- repeatable vector tracks may differ by at most `0.02` across the loop seam;
- repeatable rotations may differ by at most `0.05` radians;
- a nonquarantined `inPlace` motion's net hips displacement may be at most
  `0.05` model-space units;
- every nonquarantined motion must retarget to a finite, nonempty clip on both
  avatars.

Quarantined assets still have to parse and contain finite animation data, but
their failed physical policy does not block production while they remain
unselectable. These checks do not replace visual audition: framing, foot slide,
contacts, mid-clip root travel, fade quality, visual seam quality, gaze/expression
compatibility, and premise coherence still require review on both avatars.

Record the result by correcting the motion's declarative manifest metadata,
including role, loop, fade, reduced-motion safety, availability, and premise.
Keep a questionable clip `quarantined`, or mark a prop-dependent clip
`explicitOnly`, until it passes. Do not add motion-specific controller or
behavior-director branches to compensate for a bad clip or incorrect metadata.
After every manifest correction, run `npm run check`, regenerate the embedded
output with `npm run sync:embedded`, and review the generated inventory diff.

The files under `public/models/`, `public/motions/`, `public/motions-v2/`, and
`public/dances/` are immutable inputs. The build copies the manifest-listed
inventory to generated `dist/` output without modifying it.

## Production motion policy

The desktop integration keeps motion selection declarative. Only manifest clips
declared as enabled, premise-free, repeatable idles may become persistent body
carriers. Thinking and talking assets are bounded one-shots chosen by the
behavior director; streaming uses restrained procedural vowel expressions
continuously and only occasional full-body talking gestures. No conspicuous
talking clip is hard-looped for the duration of a response.

Production resources are generated from the tracked sources and committed under
`Embedded/` for deterministic native packaging. Generated `dist/`,
`node_modules`, TypeScript sources, tests, source maps, development controls,
and remote references in executable HTML, JavaScript, or CSS are not shipped in
the macOS application bundle. The byte-identical VRM files retain inert
license/source URLs in binary metadata; the production CSP and WebKit file-read
scope prevent those strings from becoming network access.

To replace a motion, update its manifest path and physical policy, the semantic
behavior definition that owns it, relevant tests, and the generated production
asset inventory. Do not add asset-specific branches to the behavior director.
An enabled repeatable motion must pass the automated seam limits and manual
two-avatar loop review before it can ship as a persistent carrier.

Renderer failure is intentionally nonfatal to the desktop app. The native
status menu exposes **Retry Character** after fallback while the Codex session,
panel, and pending requests continue operating. For a build-time failure, run
`npm run check` first. If an embedded freshness check fails, run
`npm run sync:embedded`, inspect the generated diff, and run the check again. A
missing dependency affects renderer development only; use the explicit
bootstrap command above. It does not prevent a normal Xcode build from staging
the already-reviewed embedded renderer.
