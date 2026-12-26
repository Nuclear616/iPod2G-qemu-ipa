#!/usr/bin/env bash
# Make spare ones of an engine's framework, for the later starts: see Sources/EngineLibrary.c.
# Usage: engine/make-spares.sh <framework> <last-number> <output-directory>
set -euo pipefail

FRAMEWORK="${1:?Pass the framework}"
LAST="${2:?Pass the number of the last one}"
OUTPUT="${3:?Pass an output directory}"
NAME="$(basename "$FRAMEWORK" .framework)"

mkdir -p "$OUTPUT"
for number in $(seq 2 "$LAST"); do
  SPARE="$OUTPUT/$NAME$number.framework"
  rm -rf "$SPARE"
  mkdir "$SPARE"
  cp "$FRAMEWORK/$NAME" "$SPARE/$NAME$number"
  cp "$FRAMEWORK/Info.plist" "$SPARE/Info.plist"
  chmod 755 "$SPARE/$NAME$number"
  plutil -replace CFBundleExecutable -string "$NAME$number" "$SPARE/Info.plist"
  plutil -replace CFBundleIdentifier -string "com.nuclear616.ipod2gqemu.$NAME$number" "$SPARE/Info.plist"
  codesign -f -s - "$SPARE/$NAME$number"  # Whoever installs the app signs it again.
done
ls -l "$OUTPUT"
