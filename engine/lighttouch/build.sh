#!/usr/bin/env bash
# Build the engine of LightTouch (samhenrigold/qemu-ios, GPL-2.0-or-later) as a framework for the app.
# Usage: engine/lighttouch/build.sh <qemu-source-directory> <utm-source-directory> <angle-directory> <output-directory>
#
# It is a library of its own, because it and the app's first engine are both QEMU and cannot be linked into one
# program, and because the app loads another copy of it for each device that it starts.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QEMU_SOURCE="$(cd "${1:?Pass the checked-out samhenrigold/qemu-ios source directory}" && pwd)"
UTM_SOURCE="$(cd "${2:?Pass the checked-out UTM source directory}" && pwd)"
ANGLE="$(cd "${3:?Pass what .github/scripts/build-angle.sh made}" && pwd)"
mkdir -p "${4:?Pass an output directory}"
OUTPUT="$(cd "$4" && pwd)"
NAME=LightTouchEngine
MINIMUM=17.0
JOBS="${NCPU:-4}"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
TARGET="-target arm64-apple-ios$MINIMUM -isysroot $SDK"
WORK="$PWD/build/lighttouch-dependencies"
PREFIX="$WORK/prefix"

bash "$HERE/../../.github/scripts/build-ios-sysroot.sh" "$QEMU_SOURCE" "$UTM_SOURCE"
DEPS="$UTM_SOURCE/scripts/sysroot-iOS-arm64"

# ---- Ciphers (Nettle), and audio and video (FFmpeg) ----
rm -rf "$WORK"
mkdir -p "$PREFIX"
(
  cd "$WORK"
  curl -fsSL --retry 5 -o nettle.tar.gz https://ftp.gnu.org/gnu/nettle/nettle-3.10.2.tar.gz
  echo "fe9ff51cb1f2abb5e65a6b8c10a92da0ab5ab6eaf26e7fc2b675c45f1fb519b5  nettle.tar.gz" | shasum -a 256 -c -
  tar -xf nettle.tar.gz
  cd nettle-3.10.2
  ./configure --host=aarch64-apple-darwin --prefix="$PREFIX" --libdir="$PREFIX/lib" \
    --disable-shared --enable-static --disable-public-key --disable-openssl --disable-documentation \
    CC="clang $TARGET" CC_FOR_BUILD="clang" CFLAGS="-O2"
  make -j"$JOBS"
  make install
)
(
  cd "$WORK"
  git clone --quiet --depth 1 --branch n9.0.1 https://github.com/FFmpeg/FFmpeg ffmpeg
  test "$(git -C ffmpeg rev-parse HEAD)" = bf1b838f2ab88b4f8fd83443325c782ea0e0f7fa
  cd ffmpeg
  for patch in "$QEMU_SOURCE"/contrib/ffmpeg/*.patch; do
    patch -p1 --forward < "$patch"
  done
  ./configure --prefix="$PREFIX" --enable-cross-compile --target-os=darwin --arch=arm64 \
    --cc="clang $TARGET" --as="clang $TARGET" --enable-pic \
    --disable-everything --disable-autodetect --disable-programs --disable-doc \
    --disable-avdevice --disable-avformat --disable-avfilter --disable-swscale --disable-swresample \
    --enable-decoder=aac,mp3,alac,h264 --enable-encoder=aac --enable-static --disable-shared
  make -j"$JOBS"
  make install
)

# ---- The engine ----
for patch in "$HERE"/patches/*.patch; do
  echo "Applying $(basename "$patch")"
  patch -d "$QEMU_SOURCE" -p1 --forward --fuzz=0 < "$patch"
done

export PKG_CONFIG="$DEPS/host/bin/pkg-config"
export PKG_CONFIG_PATH=
export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig:$DEPS/lib/pkgconfig"
export PKG_CONFIG_ALLOW_CROSS=1

BUILD="$QEMU_SOURCE/build"
rm -rf "$BUILD"
mkdir -p "$BUILD"
cd "$BUILD"
# What the guest draws with OpenGL ES goes to ANGLE, a framework of its own in the app. The OpenGLES framework of iOS
# is off, as the engine can only draw with version 1 of OpenGL ES there.
../configure \
  --cross-prefix= \
  --cc="clang $TARGET" --cxx="clang++ $TARGET" --objcc="clang $TARGET" \
  --cpu=aarch64 \
  --target-list=arm-softmmu \
  --without-default-devices --with-devices-arm=lighttouch \
  --without-default-features \
  --enable-system --enable-tcg --enable-pixman --enable-slirp --enable-nettle --enable-fdt=internal \
  --with-coroutine=ucontext \
  --disable-pie --disable-werror \
  -Dltm_opengles=disabled -Dltm_angle_only=true -Dltm_angle_prefix="$ANGLE" \
  --extra-cflags="-include sys/mount.h -I$DEPS/include" \
  --extra-ldflags="-L$DEPS/lib -lucontext -lcrypto"
ninja -j"$JOBS" qemu-system-arm-unsigned

# LightTouch makes its library from QEMU's own link step. Do the same for iOS.
RELINK="$BUILD/make-framework.sh"
python3 - "$QEMU_SOURCE/contrib/macos-app/make-dylib-macos.sh" "$RELINK" "$QEMU_SOURCE" "$NAME" <<'PY'
import pathlib, sys
source, target, qemu, name = sys.argv[1:]
text = pathlib.Path(source).read_text()
for old, new in (
    ('SRC="$(cd "$(dirname "$0")/../.." && pwd)"', f'SRC="{qemu}"'),
    ('LIBNAME="libqemu-arm.dylib"', f'LIBNAME="{name}"'),
    (' \\\n    -mmacosx-version-min=12.0', ''),
    ('pkg-config --cflags', '"$PKG_CONFIG" --cflags'),
    ('ninja qemu-system-arm >/dev/null\n', ''),
    ('"@rpath/$LIBNAME"', '"@rpath/$LIBNAME.framework/$LIBNAME"'),
    (' -Wl,-undefined,dynamic_lookup', ''),
):
    if text.count(old) != 1:
        sys.exit(f"make-dylib-macos.sh has changed: {old!r}")
    text = text.replace(old, new)
pathlib.Path(target).write_text(text)
PY
bash "$RELINK" "$BUILD"

bash "$HERE/../make-framework.sh" "$BUILD/$NAME" "$MINIMUM" "$OUTPUT"
cp "$QEMU_SOURCE/COPYING" "$OUTPUT/COPYING.LightTouchEngine"
