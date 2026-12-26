#!/usr/bin/env bash
set -euo pipefail

QEMU_SOURCE_INPUT="${1:?Pass the checked-out devos50/qemu-ios source directory}"
UTM_SOURCE_INPUT="${2:?Pass the checked-out UTM source directory}"
APP_SOURCE="$(cd "${3:-$PWD}" && pwd)"
QEMU_SOURCE="$(cd "$QEMU_SOURCE_INPUT" && pwd)"
UTM_SOURCE="$(cd "$APP_SOURCE/$UTM_SOURCE_INPUT" && pwd)"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
OUTPUT="$PWD/build/qemu-runtime"
DEPS="$UTM_SOURCE/scripts/sysroot-iOS-arm64"
mkdir -p "$OUTPUT"

bash "$APP_SOURCE/.github/scripts/build-ios-sysroot.sh" "$QEMU_SOURCE" "$UTM_SOURCE"

export PKG_CONFIG="$DEPS/host/bin/pkg-config"
export PKG_CONFIG_PATH="$DEPS/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig"
export PKG_CONFIG_ALLOW_CROSS=1

bash "$APP_SOURCE/engine/prepare-source.sh" "$QEMU_SOURCE"

# Only the iPod machine and the features it needs are built. iOS has no usable
# ucontext or sigaltstack, hence libucontext (see engine/patches).
rm -rf "$QEMU_SOURCE/build"
mkdir -p "$QEMU_SOURCE/build"
cd "$QEMU_SOURCE/build"
../configure \
  --cross-prefix= \
  --cc="clang -target arm64-apple-ios15.0 -isysroot $SDK" \
  --cxx="clang++ -target arm64-apple-ios15.0 -isysroot $SDK" \
  --cpu=aarch64 \
  --target-list=arm-softmmu \
  --without-default-devices --with-devices-arm=ipod \
  --without-default-features \
  --enable-system --enable-tcg --enable-pixman --enable-slirp \
  --with-coroutine=ucontext \
  --disable-werror \
  --extra-cflags="-include sys/mount.h -DQEMU_IOS_JIT -I$DEPS/include" \
  --extra-ldflags="-L$DEPS/lib -lucontext -lcrypto"

# Everything is compiled here, but the emulator itself cannot link: it lacks the
# JIT functions which the app provides. Build its inputs and skip that step.
"$APP_SOURCE/engine/collect-runtime.py" --list "$PWD" > emulator-inputs.txt
xargs ninja -j"${NCPU:-4}" < emulator-inputs.txt

mkdir -p "$OUTPUT/ios-dependencies"
find "$DEPS/lib" -maxdepth 1 -type f -name '*.a' -exec cp {} "$OUTPUT/ios-dependencies/" \;
"$APP_SOURCE/engine/collect-runtime.py" "$PWD" "$OUTPUT"
xcrun lipo "$OUTPUT/archives/libqemu-objects.a" -verify_arch arm64
cp "$QEMU_SOURCE/COPYING" "$OUTPUT/"
echo "QEMU runtime collected in $OUTPUT"
