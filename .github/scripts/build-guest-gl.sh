#!/usr/bin/env bash
# Build the OpenGL ES of the guest: the OpenGLES framework of LightTouch, which hands every call to the engine.
# Usage: .github/scripts/build-guest-gl.sh <qemu-source-directory> <output-directory>
#
# LightTouch links it with the SDK of iPhone OS 3.1.3. Only the names of the functions that it calls matter, and
# setting a device up checks that its system has all of them. So take the names from the SDK of today.
set -euo pipefail

CONTRIB="$(cd "${1:?Pass the checked-out samhenrigold/qemu-ios source directory}" && pwd)/contrib"
mkdir -p "${2:?Pass an output directory}"
OUTPUT="$(cd "$2" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
mkdir -p "$WORK/sdk/usr/lib"
ln -s "$SDK/usr/include" "$WORK/sdk/usr/include"
{
  echo '--- !tapi-tbd'
  echo 'tbd-version: 4'
  echo 'targets: [ armv7-ios ]'
  echo "install-name: '/usr/lib/libSystem.B.dylib'"
  echo 'exports:'
  echo '  - targets: [ armv7-ios ]'
  echo '    symbols: ['
  {
    grep -oE '[ ,]_[A-Za-z0-9_]+' "$SDK/usr/lib/libSystem.tbd" | tr -d ' ,'
    # what the compiler calls on processors that cannot divide
    printf '%s\n' ___divsi3 ___modsi3 ___udivsi3 ___umodsi3 ___divdi3 ___moddi3 ___udivdi3 ___umoddi3 \
      ___fixdfdi ___fixsfdi ___fixunsdfdi ___fixunssfdi ___floatdidf ___floatdisf ___floatundidf ___floatundisf
  } | sort -u | sed 's/$/,/'
  echo '      dyld_stub_binder ]'
  echo '...'
} > "$WORK/sdk/usr/lib/libSystem.tbd"

# - The headers of the compiler itself, which the old SDK had among its own.
# - The linker would add a table for Apple's shared cache, and have calls bound when they are first made. -bind_at_load
#   has them bound at once, but still through lazy pointers, whose contents a relocation as iPhone OS 2 knows it would
#   add to. Make them ordinary pointers, which dyld fills in by name.
python3 - "$CONTRIB/gles-public/build.sh" "$(xcrun clang -print-resource-dir)/include" <<'PY'
import pathlib, sys
path, headers = pathlib.Path(sys.argv[1]), sys.argv[2]
text = path.read_text()
old = "-D_FORTIFY_SOURCE=0"
if text.count(old) != 1:
    sys.exit("gles-public/build.sh has changed")
text = text.replace(old, f"{old} -isystem '{headers}'")
old = "-compatibility_version 1.0"
if text.count(old) != 1:
    sys.exit("gles-public/build.sh has changed")
path.write_text(text.replace(old, f"-bind_at_load -not_for_dyld_shared_cache {old}"))

path = path.parent.parent / "armv6-toolchain/machotool.c"
text = path.read_text()
old = "    char relocated[160] = \"\";\n"
if text.count(old) != 1:
    sys.exit("machotool.c has changed")
path.write_text(text.replace(old, """    off = 28;
    for (uint32_t c = 0; legacy && c < ncmds; c++) {
        for (uint32_t k = 0; rd32(&b, off) == LC_SEGMENT && k < rd32(&b, off + 48); k++) {
            uint64_t s = off + 56 + 68 * (uint64_t)k;
            if ((rd32(&b, s + 56) & 0xFF) != 7)  /* S_LAZY_SYMBOL_POINTERS */
                continue;
            wr32(&b, s + 56, (rd32(&b, s + 56) & ~0xFFu) | S_NON_LAZY_SYMBOL_POINTERS);
            for (uint32_t i = 0; i < rd32(&b, s + 36); i += 4)
                wr32(&b, rd32(&b, s + 40) + i, 0);
        }
        off += rd32(&b, off + 4);
    }
""" + old))
PY
ARMV6_SDK="$WORK/sdk" bash "$CONTRIB/gles-public/build.sh" "$OUTPUT/OpenGLES"
cp "$CONTRIB/../include/hw/arm/guest-services/gles-names.h" "$OUTPUT/"
