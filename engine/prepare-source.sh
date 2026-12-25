#!/usr/bin/env bash
# Apply this app's changes to a clean devos50/qemu-ios checkout.
# Usage: engine/prepare-source.sh <qemu-source-directory>
set -euo pipefail

ENGINE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QEMU_SOURCE="$(cd "${1:?Pass the qemu-ios source directory}" && pwd)"
STAMP="$QEMU_SOURCE/.ios-app-patches"

# The bridge itself is copied on every run, so edits only need a rebuild.
cp "$ENGINE/ios-bridge.c" "$QEMU_SOURCE/ui/ios-bridge.c"
cp "$ENGINE/../Sources/QEMUBridge.h" "$QEMU_SOURCE/include/QEMUBridge.h"

WANTED="$(cat "$ENGINE"/patches/*.patch | shasum -a 256 | cut -d' ' -f1)"
if [[ -f "$STAMP" ]]; then
  if [[ "$(cat "$STAMP")" == "$WANTED" ]]; then
    echo "Engine patches are already applied."
    exit 0
  fi
  echo "Different engine patches are applied to $QEMU_SOURCE; start from a clean checkout." >&2
  exit 1
fi
for patch in "$ENGINE"/patches/*.patch; do
  echo "Applying $(basename "$patch")"
  patch -d "$QEMU_SOURCE" -p1 --forward --fuzz=0 < "$patch"
done
echo "$WANTED" > "$STAMP"
