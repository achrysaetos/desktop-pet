#!/bin/bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: build-xcode-resources.sh RESOURCES_DIRECTORY" >&2
  exit 64
fi

SCRIPT_DIRECTORY="$(cd "$(dirname "$0")" && pwd -P)"
CHARACTER_DIRECTORY="$(cd "$SCRIPT_DIRECTORY/.." && pwd -P)"
EMBEDDED_DIRECTORY="$CHARACTER_DIRECTORY/Embedded"
PUBLIC_DIRECTORY="$CHARACTER_DIRECTORY/public"
PRODUCTION_MOTION_ALLOWLIST="$CHARACTER_DIRECTORY/production-motion-assets.txt"
RESOURCES_DIRECTORY="$1"

case "$RESOURCES_DIRECTORY" in
  /*/Contents/Resources/Character) ;;
  *)
    echo "Refusing unsafe Character resource destination: $RESOURCES_DIRECTORY" >&2
    exit 64
    ;;
esac
case "$RESOURCES_DIRECTORY" in
  *"/../"*|*"/./"*|*"//"*)
    echo "Refusing non-normalized Character resource destination: $RESOURCES_DIRECTORY" >&2
    exit 64
    ;;
esac
if [[ -L "$RESOURCES_DIRECTORY" ]]; then
  echo "Refusing symlinked Character resource destination: $RESOURCES_DIRECTORY" >&2
  exit 1
fi

RESOURCES_PARENT="${RESOURCES_DIRECTORY%/Character}"
if [[ ! -d "$RESOURCES_PARENT" ]]; then
  echo "Refusing unsafe Character resource destination: $RESOURCES_DIRECTORY" >&2
  exit 64
fi
CANONICAL_RESOURCES_PARENT="$(cd "$RESOURCES_PARENT" && pwd -P)"
CANONICAL_RESOURCES_DIRECTORY="$CANONICAL_RESOURCES_PARENT/Character"
if [[
  "$CANONICAL_RESOURCES_DIRECTORY" == "$CHARACTER_DIRECTORY" ||
  "$CANONICAL_RESOURCES_DIRECTORY" == "$CHARACTER_DIRECTORY/"* ||
  "$CHARACTER_DIRECTORY" == "$CANONICAL_RESOURCES_DIRECTORY/"*
]]; then
  echo "Refusing destination that aliases the source Character directory: $RESOURCES_DIRECTORY" >&2
  exit 1
fi
case "$CANONICAL_RESOURCES_PARENT" in
  */Contents/Resources) ;;
  *)
    echo "Refusing unsafe Character resource parent: $CANONICAL_RESOURCES_PARENT" >&2
    exit 64
    ;;
esac
RESOURCES_DIRECTORY="$CANONICAL_RESOURCES_DIRECTORY"

embedded_files=(
  "production.html"
  "assets/character.js"
  "assets/production.css"
)
catalog_files=(
  "models/female.vrm"
  "models/male.vrm"
)
if [[ -L "$PRODUCTION_MOTION_ALLOWLIST" || ! -f "$PRODUCTION_MOTION_ALLOWLIST" ]]; then
  echo "Invalid generated production motion allowlist. Run: cd Character && npm run generate:motions" >&2
  exit 1
fi
while IFS= read -r relative_path || [[ -n "$relative_path" ]]; do
  case "$relative_path" in
    ""|/*|../*|*/../*|*\\*)
      echo "Invalid production motion allowlist path: $relative_path" >&2
      exit 1
      ;;
  esac
  if [[ "$relative_path" != *.vrma ]]; then
    echo "Invalid production motion allowlist extension: $relative_path" >&2
    exit 1
  fi
  catalog_files+=("$relative_path")
done < "$PRODUCTION_MOTION_ALLOWLIST"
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
expected_directories=("assets" "models")
for relative_path in "${catalog_files[@]}"; do
  relative_directory="${relative_path%/*}"
  already_expected=false
  for expected_directory in "${expected_directories[@]}"; do
    if [[ "$expected_directory" == "$relative_directory" ]]; then
      already_expected=true
      break
    fi
  done
  if [[ "$already_expected" == false ]]; then
    expected_directories+=("$relative_directory")
  fi
done
mkdir -p "$RESOURCES_DIRECTORY"
for relative_path in "${expected_directories[@]}"; do
  mkdir -p "$RESOURCES_DIRECTORY/$relative_path"
done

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
