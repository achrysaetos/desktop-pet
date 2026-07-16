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
# or both:
npm run check
```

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

Production resources are built from these tracked sources. Generated `dist/`,
`node_modules`, TypeScript sources, tests, source maps, development controls,
and remote URLs are not shipped in the macOS application bundle.
