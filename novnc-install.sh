#!/usr/bin/env bash
set -uo pipefail

# Copyright (c) 2024-2026 Murr
# https://github.com/vtstv/novnc-install
# License: MIT
#
# Entrypoint launcher for running directly from the repository checkout.
# For a standalone single-file script, run ./scripts/build.sh or download from GitHub Releases.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SRC_DIR="$SCRIPT_DIR/src"

if [[ ! -d "$SRC_DIR" ]]; then
  echo "Error: src/ directory not found next to $0." >&2
  echo "Download the standalone release bundle from GitHub Releases or clone the full repository." >&2
  exit 1
fi

mapfile -t _modules < <(LC_ALL=C find "$SRC_DIR" -maxdepth 1 -type f -name '[0-9][0-9]-*.sh' | LC_ALL=C sort)
if [[ ${#_modules[@]} -eq 0 ]]; then
  echo "Error: No module files found in $SRC_DIR." >&2
  exit 1
fi

for _mod in "${_modules[@]}"; do
  [[ "$(basename "$_mod")" == "99-main.sh" ]] && continue
  # shellcheck disable=SC1090
  source "$_mod"
done

# shellcheck source=src/99-main.sh
source "$SRC_DIR/99-main.sh" "$@"
