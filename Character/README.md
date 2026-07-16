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

Production assets are licensed, validated inputs described in
`ProductionAssets/production-assets.json`. The current proof-of-concept files
are retained only in the ignored `LocalAssets/` directory and never enter a
distributable Release. See [ASSETS.md](ASSETS.md) for the complete policy and
layout.

The production runtime uses the logical `models/` and `motions/` paths only
after an approved asset set is packaged. Until then, `npm run build:release`
fails at the asset-validation gate by design.
