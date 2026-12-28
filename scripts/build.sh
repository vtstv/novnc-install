#!/usr/bin/env bash
set -euo pipefail

# Copyright (c) 2024-2026 Murr
# https://github.com/vtstv/novnc-install
# License: MIT
#
# Build the standalone single-file installer from src/*.sh modules into dist/.
# Usage:
#   ./scripts/build.sh              # Build dist/novnc-install.sh (+ .sha256)
#   ./scripts/build.sh --check      # Verify dist/novnc-install.sh matches src/*.sh
#   ./scripts/build.sh --out PATH   # Write bundled script to a custom path

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SRC_DIR="$ROOT_DIR/src"
OUT_DIR="$ROOT_DIR/dist"
OUT_FILE="$OUT_DIR/novnc-install.sh"
CHECK_ONLY="false"
CUSTOM_OUT="false"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)
      CHECK_ONLY="true"
      shift
      ;;
    --out)
      [[ $# -ge 2 ]] || { echo "Error: --out requires a path." >&2; exit 1; }
      OUT_FILE="$2"
      OUT_DIR="$(dirname "$OUT_FILE")"
      CUSTOM_OUT="true"
      shift 2
      ;;
    *)
      echo "Usage: $0 [--check] [--out PATH]" >&2
      exit 1
      ;;
  esac
done

if [[ ! -d "$SRC_DIR" ]]; then
  echo "Error: Source directory not found: $SRC_DIR" >&2
  exit 1
fi

mapfile -t MODULES < <(LC_ALL=C find "$SRC_DIR" -maxdepth 1 -type f -name '[0-9][0-9]-*.sh' | LC_ALL=C sort)
if [[ ${#MODULES[@]} -eq 0 ]]; then
  echo "Error: No module files matching [0-9][0-9]-*.sh in $SRC_DIR" >&2
  exit 1
fi

TMP_FILE="$(mktemp)"
trap 'rm -f "$TMP_FILE"' EXIT

first="true"
for mod in "${MODULES[@]}"; do
  if [[ "$first" == "true" ]]; then
    tr -d '\r' < "$mod" >> "$TMP_FILE"
    first="false"
  else
    # Strip per-module copyright header so the bundled file has a single header at the top
    tr -d '\r' < "$mod" | awk '
      NR==1 && $0=="# Copyright (c) 2024-2026 Murr" { skip=1; next }
      skip==1 && ($0=="# https://github.com/vtstv/novnc-install" || $0=="# License: MIT" || $0=="") {
        if ($0=="") skip=0
        next
      }
      { skip=0; print }
    ' >> "$TMP_FILE"
  fi
done

bash -n "$TMP_FILE"

if [[ "$CHECK_ONLY" == "true" ]]; then
  if [[ ! -f "$OUT_FILE" ]]; then
    echo "Error: $OUT_FILE does not exist. Run ./scripts/build.sh first." >&2
    exit 1
  fi
  if ! cmp -s "$TMP_FILE" "$OUT_FILE"; then
    echo "Error: $OUT_FILE is out of sync with src/*.sh. Run ./scripts/build.sh to rebuild." >&2
    diff -u "$OUT_FILE" "$TMP_FILE" | head -n 40 || true
    exit 1
  fi
  echo "OK: $OUT_FILE matches ${#MODULES[@]} modules in src/ ($(wc -l < "$TMP_FILE") lines)."
  exit 0
fi

mkdir -p "$OUT_DIR"
mv "$TMP_FILE" "$OUT_FILE"
chmod 755 "$OUT_FILE"

if [[ "$CUSTOM_OUT" != "true" ]]; then
  if command -v sha256sum >/dev/null 2>&1; then
    (cd "$OUT_DIR" && sha256sum "$(basename "$OUT_FILE")" > "$(basename "$OUT_FILE").sha256")
  elif command -v shasum >/dev/null 2>&1; then
    (cd "$OUT_DIR" && shasum -a 256 "$(basename "$OUT_FILE")" > "$(basename "$OUT_FILE").sha256")
  fi
fi

echo "Built $OUT_FILE from ${#MODULES[@]} modules ($(wc -l < "$OUT_FILE") lines, $(wc -c < "$OUT_FILE") bytes)."
