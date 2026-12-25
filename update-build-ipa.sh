#!/usr/bin/env bash
set -euo pipefail

# Update, build the iOS QEMU runtime, compile the app, and package an unsigned IPA.
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"
BRANCH="work/ios-qemu-runtime"

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  echo "Error: run this script from inside the iPod2GQEMU git repository." >&2
  exit 1
fi
CURRENT_BRANCH="$(git branch --show-current)"
if [[ "$CURRENT_BRANCH" != "$BRANCH" ]]; then
  echo "Error: this script only runs on branch $BRANCH (current: $CURRENT_BRANCH)." >&2
  echo "Please checkout the required branch manually; this script will not switch branches." >&2
  exit 1
fi

echo "== Updating current branch =="
git pull --ff-only origin "$BRANCH"
git submodule update --init --recursive

# Resolve source folders, allowing overrides for nonstandard checkout layouts.
QEMU_DIR="${QEMU_SOURCE_DIR:-}"
UTM_DIR="${UTM_SOURCE_DIR:-}"
if [[ -z "$QEMU_DIR" ]]; then
  for candidate in upstream-qemu-ios qemu-ios qemu qemu-archives/upstream-qemu; do
    if [[ -f "$candidate/configure" ]]; then QEMU_DIR="$candidate"; break; fi
  done
fi
if [[ -z "$UTM_DIR" ]]; then
  for candidate in UTM utm; do
    if [[ -f "$candidate/scripts/build_ios_qemu_deps.sh" ]]; then UTM_DIR="$candidate"; break; fi
  done
fi

if [[ -z "$QEMU_DIR" || ! -f "$QEMU_DIR/configure" ]]; then
  echo "Error: couldn't locate QEMU source (folder containing configure)." >&2
  echo "Set QEMU_SOURCE_DIR=/path/to/upstream-qemu-ios and rerun." >&2
  exit 1
fi
if [[ -z "$UTM_DIR" || ! -f "$UTM_DIR/scripts/build_ios_qemu_deps.sh" ]]; then
  echo "Error: couldn't locate UTM source (scripts/build_ios_qemu_deps.sh missing)." >&2
  echo "Set UTM_SOURCE_DIR=/path/to/UTM and rerun." >&2
  exit 1
fi

echo "== Building QEMU runtime archive =="
bash .github/scripts/build-ios-qemu-runtime.sh "$QEMU_DIR" "$UTM_DIR" "$ROOT"

echo "== Generating Xcode project =="
xcodegen generate
echo "== Building iOS app =="
mkdir -p build/DerivedData
xcodebuild \
  -project iPod2GQEMU.xcodeproj \
  -scheme iPod2GQEMU \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO \
  build 2>&1 | tee build.log

APP_PATH="$ROOT/build/DerivedData/Build/Products/Release-iphoneos/iPod2GQEMU.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "Error: built app bundle not found at $APP_PATH" >&2
  exit 1
fi

echo "== Packaging IPA =="
IPA_ROOT="$ROOT/build/ipa"
rm -rf "$IPA_ROOT"
mkdir -p "$IPA_ROOT/Payload"
cp -R "$APP_PATH" "$IPA_ROOT/Payload/"
(
  cd "$IPA_ROOT"
  /usr/bin/zip -qry "$ROOT/iPod2GQEMU.ipa" Payload
)
echo "Success: $ROOT/iPod2GQEMU.ipa"
