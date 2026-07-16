# Character asset policy

The original proof-of-concept avatars declare that redistribution and
modification are prohibited. The motion files do not contain sufficient
license provenance. They are therefore local development inputs, not
distributable application resources.

## Local development

Place local-only files beneath `Character/LocalAssets` using this layout:

```text
LocalAssets/
  models/female.vrm
  models/male.vrm
  motions/standing_idle.vrma
  motions/talking.vrma
  motions/arms_hip_hop_dance.vrma
  motions/snake_hip_hop_dance.vrma
  motions/thoughtful_head_nod.vrma
  motions/thoughtful_head_shake.vrma
```

The directory is ignored by Git. Debug packaging may use it, but Release
packaging never does.

## Production assets

Licensed replacements belong beneath `Character/ProductionAssets` and must
be described by `production-assets.json`. Every entry records its SHA-256,
credit, provenance, license, and explicit redistribution/modification rights.

The validator additionally requires two VRM 1.0 avatars (`female`, `male`),
all six named VRM Animation 1.0 motions, self-contained GLB files, required
humanoid/facial/look-at/spring-bone metadata, and a combined asset size below
25,000,000 bytes. A distributable Release remains blocked while the manifest
is intentionally empty.

Validate a completed asset set with:

```sh
node scripts/validate-assets.mjs \
  --manifest ProductionAssets/production-assets.json \
  --root ProductionAssets \
  --max-bytes 25000000
```
