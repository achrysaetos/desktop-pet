#!/bin/bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: build-xcode-resources.sh RESOURCES_DIRECTORY" >&2
  exit 64
fi

SCRIPT_DIRECTORY="$(cd "$(dirname "$0")" && pwd)"
CHARACTER_DIRECTORY="$(cd "$SCRIPT_DIRECTORY/.." && pwd)"
EMBEDDED_DIRECTORY="$CHARACTER_DIRECTORY/Embedded"
PUBLIC_DIRECTORY="$CHARACTER_DIRECTORY/public"
RESOURCES_DIRECTORY="$1"

if [[ "$RESOURCES_DIRECTORY" != */Character || "$RESOURCES_DIRECTORY" == "/Character" ]]; then
  echo "Refusing unsafe Character resource destination: $RESOURCES_DIRECTORY" >&2
  exit 64
fi
if [[ -L "$RESOURCES_DIRECTORY" ]]; then
  echo "Refusing symlinked Character resource destination: $RESOURCES_DIRECTORY" >&2
  exit 1
fi

embedded_files=(
  "production.html"
  "assets/character.js"
  "assets/production.css"
)
catalog_files=(
  "models/female.vrm"
  "models/male.vrm"
  "motions/arms_hip_hop_dance.vrma"
  "motions/snake_hip_hop_dance.vrma"
  "motions/standing_idle.vrma"
  "motions/talking.vrma"
  "motions/thoughtful_head_nod.vrma"
  "motions/thoughtful_head_shake.vrma"
)
expected_files=("${embedded_files[@]}" "${catalog_files[@]}")

for relative_path in "${embedded_files[@]}"; do
  if [[ -L "$EMBEDDED_DIRECTORY/$relative_path" || ! -f "$EMBEDDED_DIRECTORY/$relative_path" ]]; then
    echo "Invalid embedded Character resource: $relative_path. Run: cd Character && npm run sync:embedded" >&2
    exit 1
  fi
done
for relative_path in "${catalog_files[@]}"; do
  if [[ -L "$PUBLIC_DIRECTORY/$relative_path" || ! -f "$PUBLIC_DIRECTORY/$relative_path" ]]; then
    echo "Missing Character catalog asset: $relative_path" >&2
    exit 1
  fi
done

rm -rf "$RESOURCES_DIRECTORY"
mkdir -p \
  "$RESOURCES_DIRECTORY/assets" \
  "$RESOURCES_DIRECTORY/models" \
  "$RESOURCES_DIRECTORY/motions"

for relative_path in "${embedded_files[@]}"; do
  cp "$EMBEDDED_DIRECTORY/$relative_path" "$RESOURCES_DIRECTORY/$relative_path"
  if ! cmp -s "$EMBEDDED_DIRECTORY/$relative_path" "$RESOURCES_DIRECTORY/$relative_path"; then
    echo "Embedded Character resource copy mismatch: $relative_path" >&2
    exit 1
  fi
done
for relative_path in "${catalog_files[@]}"; do
  cp "$PUBLIC_DIRECTORY/$relative_path" "$RESOURCES_DIRECTORY/$relative_path"
  if ! cmp -s "$PUBLIC_DIRECTORY/$relative_path" "$RESOURCES_DIRECTORY/$relative_path"; then
    echo "Character catalog resource copy mismatch: $relative_path" >&2
    exit 1
  fi
done

expected_directories=("assets" "models" "motions")
actual_inventory="$(
  cd "$RESOURCES_DIRECTORY"
  find . -mindepth 1 -print | sed 's#^\./##' | LC_ALL=C sort
)"
expected_inventory="$(
  printf '%s\n' "${expected_directories[@]}" "${expected_files[@]}" | LC_ALL=C sort
)"
if [[ "$actual_inventory" != "$expected_inventory" ]]; then
  echo "Unexpected character resource inventory." >&2
  diff <(printf '%s\n' "$expected_inventory") <(printf '%s\n' "$actual_inventory") >&2 || true
  exit 1
fi

for relative_path in "${expected_directories[@]}"; do
  if [[ -L "$RESOURCES_DIRECTORY/$relative_path" || ! -d "$RESOURCES_DIRECTORY/$relative_path" ]]; then
    echo "Invalid Character resource directory: $relative_path" >&2
    exit 1
  fi
done
for relative_path in "${expected_files[@]}"; do
  if [[ -L "$RESOURCES_DIRECTORY/$relative_path" || ! -f "$RESOURCES_DIRECTORY/$relative_path" ]]; then
    echo "Invalid Character resource file: $relative_path" >&2
    exit 1
  fi
done
