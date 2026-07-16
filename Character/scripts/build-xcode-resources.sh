#!/bin/bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
  echo "usage: build-xcode-resources.sh DERIVED_DATA_DIRECTORY RESOURCES_DIRECTORY" >&2
  exit 64
fi

SCRIPT_DIRECTORY="$(cd "$(dirname "$0")" && pwd)"
CHARACTER_DIRECTORY="$(cd "$SCRIPT_DIRECTORY/.." && pwd)"
DERIVED_DATA_DIRECTORY="$1"
RESOURCES_DIRECTORY="$2"
BUILD_DIRECTORY="$DERIVED_DATA_DIRECTORY/desktop-pet-character-build"
STAMP_PATH="$DERIVED_DATA_DIRECTORY/desktop-pet-character.stamp"
TSC_PATH="$CHARACTER_DIRECTORY/node_modules/typescript/bin/tsc"
VITE_PATH="$CHARACTER_DIRECTORY/node_modules/vite/bin/vite.js"
VERIFIER_PATH="$CHARACTER_DIRECTORY/scripts/verify-production-build.mjs"

if [[ ! -f "$TSC_PATH" || ! -f "$VITE_PATH" ]]; then
  echo "cd Character && npm ci" >&2
  exit 1
fi

resolve_node() {
  if [[ -n "${NODE_BINARY:-}" ]]; then
    if [[ -x "$NODE_BINARY" ]]; then
      echo "$NODE_BINARY"
      return
    fi
    if command -v "$NODE_BINARY" >/dev/null 2>&1; then
      command -v "$NODE_BINARY"
      return
    fi
  fi
  if command -v node >/dev/null 2>&1; then
    command -v node
    return
  fi
  for candidate in /opt/homebrew/bin/node /usr/local/bin/node "$HOME/.local/bin/node"; do
    if [[ -x "$candidate" ]]; then
      echo "$candidate"
      return
    fi
  done
  return 1
}

NODE_PATH="$(resolve_node || true)"
if [[ -z "$NODE_PATH" ]]; then
  echo "Node.js is required to build Character resources." >&2
  exit 1
fi

while IFS='=' read -r variable _; do
  case "$variable" in
    VITE_*) unset "$variable" ;;
  esac
done < <(env)

rm -rf "$BUILD_DIRECTORY"
mkdir -p "$BUILD_DIRECTORY" "$DERIVED_DATA_DIRECTORY"

(
  cd "$CHARACTER_DIRECTORY"
  "$NODE_PATH" "$TSC_PATH" --noEmit
  "$NODE_PATH" "$VITE_PATH" build \
    --config "$CHARACTER_DIRECTORY/vite.production.config.ts" \
    --configLoader native \
    --outDir "$BUILD_DIRECTORY"
  "$NODE_PATH" "$VERIFIER_PATH" "$BUILD_DIRECTORY"
)

rm -rf "$RESOURCES_DIRECTORY"
mkdir -p "$RESOURCES_DIRECTORY"
cp -R "$BUILD_DIRECTORY/." "$RESOURCES_DIRECTORY/"
"$NODE_PATH" "$VERIFIER_PATH" "$RESOURCES_DIRECTORY"
touch "$STAMP_PATH"
