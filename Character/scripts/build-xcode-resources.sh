#!/bin/bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: build-xcode-resources.sh RESOURCES_DIRECTORY" >&2
  exit 64
fi

validate_absolute_directory_components() {
  local directory_path="$1"
  local error_label="$2"
  local current_path=""
  local component
  local -a components

  if [[ "$directory_path" != /* ]]; then
    echo "$error_label: $directory_path" >&2
    return 1
  fi
  IFS='/' read -r -a components <<< "${directory_path#/}"
  for component in "${components[@]}"; do
    if [[ -z "$component" || "$component" == "." || "$component" == ".." ]]; then
      echo "$error_label: $directory_path" >&2
      return 1
    fi
    current_path="$current_path/$component"
    if [[ -L "$current_path" || ! -d "$current_path" ]]; then
      echo "$error_label: $current_path" >&2
      return 1
    fi
  done
}

validate_source_regular_file() {
  local source_root="$1"
  local relative_path="$2"
  local invalid_file_label="$3"
  local parent_path="${relative_path%/*}"
  local current_path="$source_root"
  local component
  local -a components

  if [[ "$relative_path" == /* || "$relative_path" == *\\* || "/$relative_path/" == *"/../"* || "/$relative_path/" == *"/./"* ]]; then
    echo "$invalid_file_label: $relative_path" >&2
    return 1
  fi
  if [[ -L "$source_root" || ! -d "$source_root" ]]; then
    echo "Unsafe Character source directory: $source_root" >&2
    return 1
  fi
  if [[ "$parent_path" != "$relative_path" ]]; then
    IFS='/' read -r -a components <<< "$parent_path"
    for component in "${components[@]}"; do
      if [[ -z "$component" || "$component" == "." || "$component" == ".." ]]; then
        echo "$invalid_file_label: $relative_path" >&2
        return 1
      fi
      current_path="$current_path/$component"
      if [[ -L "$current_path" || ! -d "$current_path" ]]; then
        echo "Unsafe Character source directory: $current_path" >&2
        return 1
      fi
    done
  fi
  if [[ -L "$source_root/$relative_path" || ! -f "$source_root/$relative_path" ]]; then
    echo "$invalid_file_label: $relative_path" >&2
    return 1
  fi
}

SCRIPT_DIRECTORY="$(cd -P "$(dirname "$0")" && pwd -P)"
source "$SCRIPT_DIRECTORY/generated-character-assets.sh"
CHARACTER_DIRECTORY="$(cd -P "$SCRIPT_DIRECTORY/.." && pwd -P)"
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
validate_absolute_directory_components \
  "${RESOURCES_DIRECTORY%/Character}" \
  "Unsafe Character destination directory"

embedded_files=(
  "production.html"
  "assets/character.js"
  "assets/production.css"
)
expected_files=("${embedded_files[@]}" "${catalog_files[@]}")

for relative_path in "${embedded_files[@]}"; do
  validate_source_regular_file \
    "$EMBEDDED_DIRECTORY" \
    "$relative_path" \
    "Invalid embedded Character resource"
done
for relative_path in "${catalog_files[@]}"; do
  validate_source_regular_file \
    "$PUBLIC_DIRECTORY" \
    "$relative_path" \
    "Missing Character catalog asset"
done

rm -rf "$RESOURCES_DIRECTORY"
expected_directories=("assets" "${catalog_directories[@]}")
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
