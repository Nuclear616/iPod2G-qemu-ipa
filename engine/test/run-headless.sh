#!/usr/bin/env bash
# Boot the iPod machine on Linux without a UI, driving it through the same
# bridge that the app uses, and save screenshots.
#
# Usage: run-headless.sh <qemu-build-directory> <bootrom> <nor> <nand> <script> <output> [changes]
#
# What the guest saves is lost, unless a file to keep the changes in is given. With one,
# INSTALL can name a tar archive to unpack in the guest, and ROOTS and AUTHORITY the
# files for secure connections, see engine/patches/0012-ipod-touch-names-and-https.patch.
#
# The build directory must come from a source tree patched with
# engine/prepare-source.sh and built with: ninja qemu-system-arm
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD="$(cd "$1" && pwd)"
BOOTROM="$(realpath "$2")" NOR="$(realpath "$3")" NAND="$(realpath "$4")"
SCRIPT="$(realpath "$5")"
mkdir -p "$6"
OUTPUT="$(cd "$6" && pwd)"
CHANGES="${7:+,nand-changes=$(realpath -m "${7:-.}")}"
CHANGES+="${INSTALL:+,nand-install=$(realpath -m "${INSTALL:-.}")}"
CHANGES+="${ROOTS:+,tls-roots=$(realpath -m "${ROOTS:-.}"),tls-authority=$(realpath -m "${AUTHORITY:-.}")}"

# Reuse QEMU's own link step with the harness in place of its main().
cc -O2 -Wall -I"$HERE/../../Sources" -c "$HERE/headless-boot.c" -o "$OUTPUT/headless-boot.o"
LINK="$(ninja -C "$BUILD" -t commands qemu-system-arm | tail -n 1)"
LINK="${LINK/qemu-system-arm.p\/system_main.c.o/$OUTPUT/headless-boot.o}"
LINK="${LINK/-o qemu-system-arm /-o $OUTPUT/headless-boot }"
(cd "$BUILD" && eval "$LINK" 2>&1 | grep -v "executable stack\|This behaviour is deprecated" || true)

# The same arguments as Sources/QEMURuntime.c.
"$OUTPUT/headless-boot" "$SCRIPT" "$OUTPUT" -- \
  -M "iPod-Touch,bootrom=$BOOTROM,nand=$NAND,nor=$NOR$CHANGES" \
  -cpu arm1176 -m 128M -accel tcg,split-wx=on,tb-size=64 \
  -nic user,mac=00:23:32:6e:aa:10 \
  -display none -serial null -monitor none \
  -D "$OUTPUT/qemu.log" > "$OUTPUT/device-output.txt"
