#!/usr/bin/env bash
# Apply this app's changes to a clean checkout of samhenrigold/lighttouchmac, whose
# packages turn Apple's firmware files into devices for the engine.
# Usage: engine/lighttouch/prepare-converter.sh <lighttouchmac-directory>
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SOURCE="$(cd "${1:?Pass the lighttouchmac directory}" && pwd)"
STAMP="$SOURCE/.ios-app-patches"

[[ ! -f "$STAMP" ]] || { echo "The patches are already applied."; exit 0; }
for patch in "$HERE"/converter-patches/*.patch; do
  echo "Applying $(basename "$patch")"
  patch -d "$SOURCE" -p1 --forward --fuzz=0 < "$patch"
done
touch "$STAMP"
