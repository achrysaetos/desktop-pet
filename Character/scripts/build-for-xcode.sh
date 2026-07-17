#!/bin/sh
set -eu

character_dir="${SRCROOT:?}/Character"
staging_dir="${DERIVED_FILE_DIR:?}/CharacterRuntime-staging"
runtime_dir="${TARGET_BUILD_DIR:?}/${UNLOCALIZED_RESOURCES_FOLDER_PATH:?}/CharacterRuntime"
stamp_file="${DERIVED_FILE_DIR}/character-runtime.stamp"

rm -rf "$staging_dir" "$runtime_dir" "$stamp_file"
mkdir -p "$staging_dir" "$(dirname "$runtime_dir")"

dependency_failure() {
  echo "Character runtime dependencies are missing or incompatible." >&2
  echo "Run: (cd Character && npm ci)" >&2
  exit 1
}

command -v node >/dev/null 2>&1 || dependency_failure
command -v npm >/dev/null 2>&1 || dependency_failure
node -e 'const [major, minor] = process.versions.node.split(".").map(Number); process.exit((major === 20 && minor >= 19) || (major === 22 && minor >= 12) || major > 22 ? 0 : 1)' \
  || dependency_failure
[ -x "$character_dir/node_modules/.bin/tsc" ] || dependency_failure
[ -x "$character_dir/node_modules/.bin/vite" ] || dependency_failure
(cd "$character_dir" && npm_config_update_notifier=false npm ls --offline --depth=0 >/dev/null 2>&1) \
  || dependency_failure

mode=development
if [ "${CONFIGURATION:?}" = "Release" ]; then
  mode=production
  node "$character_dir/scripts/validate-assets.mjs" \
    --manifest "$character_dir/ProductionAssets/production-assets.json" \
    --root "$character_dir/ProductionAssets" \
    --max-bytes 25000000
fi

(
  cd "$character_dir"
  ./node_modules/.bin/tsc --noEmit
  ./node_modules/.bin/vite build --mode "$mode" --outDir "$staging_dir" --emptyOutDir
)

if [ "$mode" = "production" ]; then
  node "$character_dir/scripts/stage-assets.mjs" \
    --manifest="$character_dir/ProductionAssets/production-assets.json" \
    --root="$character_dir/ProductionAssets" \
    --output="$staging_dir"
else
  [ -d "$character_dir/LocalAssets" ] || dependency_failure
  /usr/bin/ditto "$character_dir/LocalAssets" "$staging_dir"
fi

[ -f "$staging_dir/index.html" ] || { echo "Character runtime is missing index.html" >&2; exit 1; }
[ -d "$staging_dir/assets" ] || { echo "Character runtime is missing hashed Vite assets" >&2; exit 1; }
find "$staging_dir/assets" -type f -name 'index-*.js' -print | grep -q . \
  || { echo "Character runtime is missing its hashed JavaScript entry" >&2; exit 1; }

for relative_path in \
  models/female.vrm \
  models/male.vrm \
  motions/standing_idle.vrma \
  motions/talking.vrma \
  motions/arms_hip_hop_dance.vrma \
  motions/snake_hip_hop_dance.vrma \
  motions/thoughtful_head_nod.vrma \
  motions/thoughtful_head_shake.vrma
do
  [ -f "$staging_dir/$relative_path" ] \
    || { echo "Character runtime is missing $relative_path" >&2; exit 1; }
done

forbidden="$({
  find "$staging_dir" -type d -name node_modules -print
  find "$staging_dir" -type f \( \
    -name package.json -o \
    -name package-lock.json -o \
    -name '*.ts' -o \
    -name '*.tsx' -o \
    -name '*.map' -o \
    -name 'server*' -o \
    -name node \
  \) -print
} | head -1)"
[ -z "$forbidden" ] || { echo "Forbidden character bundle entry: $forbidden" >&2; exit 1; }

if [ "$mode" = "production" ]; then
  packaged_bytes="$(find "$staging_dir" -type f -print0 | xargs -0 stat -f '%z' | awk '{ total += $1 } END { print total + 0 }')"
  [ "$packaged_bytes" -lt 25000000 ] \
    || { echo "CharacterRuntime must be less than 25000000 packaged bytes; found $packaged_bytes" >&2; exit 1; }
fi

/usr/bin/ditto "$staging_dir" "$runtime_dir"
touch "$stamp_file"
