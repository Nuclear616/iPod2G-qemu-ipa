#!/usr/bin/env bash
# Build what iOS 4 and later need once, before their first start: it_keybag of
# LightTouch, which makes the keys of the guest's data protection.
# Usage: engine/lighttouch/guest-tools.sh <qemu-source-directory> <output-directory>
#
# LightTouch links it with the iPhone SDKs of 2010. Only the names of the
# functions that it calls matter, so a stub with those names does here.
set -euo pipefail

CONTRIB="$(cd "${1:?Pass the checked-out samhenrigold/qemu-ios source directory}" && pwd)/contrib"
mkdir -p "${2:?Pass an output directory}"
OUTPUT="$(cd "$2" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/sdk/usr/lib"
ln -s "$(xcrun --sdk iphoneos --show-sdk-path)/usr/include" "$WORK/sdk/usr/include"
export ARMV6_SDK="$WORK/sdk"
export TMPDIR="$WORK"
RESOURCES="$(xcrun clang -print-resource-dir)/include"

build() { # <architecture> <output name> [compiler flags...]
  export GUEST_ARCH="$1"
  local name="$2" object="$WORK/$2.o"
  shift 2
  . "$CONTRIB/armv6-toolchain/armv6.sh"
  cc6 "$CONTRIB/it-keybag/it_keybag.c" "$object" -isystem "$RESOURCES" -D_FORTIFY_SOURCE=0 "$@"
  {
    echo '--- !tapi-tbd'
    echo 'tbd-version: 4'
    echo 'targets: [ armv7-ios ]'
    echo "install-name: '/usr/lib/libSystem.B.dylib'"
    echo 'exports:'
    echo '  - targets: [ armv7-ios ]'
    echo "    symbols: [ $(xcrun nm -u "$object" | awk '{ print $NF }' | sort -u | paste -sd, - | sed 's/,/, /g'), dyld_stub_binder ]"
    echo '...'
  } > "$WORK/sdk/usr/lib/libSystem.tbd"
  cat "$WORK/sdk/usr/lib/libSystem.tbd"
  link6 -execute "$OUTPUT/$name" "$object"
  ldid -S "$OUTPUT/$name"
  file "$OUTPUT/$name"
}

build armv7 it_keybag
# The iPod touch 2G has one volume, with the data in /private/var.
build armv6 it_keybag-armv6 \
  '-DDATA_DEV="/dev/disk0s1"' '-DDATA_MNT="/mnt1"' '-DDATA_DIR="/mnt1/private/var"'
