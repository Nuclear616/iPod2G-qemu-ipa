#!/usr/bin/env bash
# Build the engine for the iPod touch 2G with version 2.1.1 (devos50/qemu-ios) as a framework for the app.
# Usage: build-ios-qemu-runtime.sh <qemu-source-directory> <utm-source-directory> [app-source-directory]
set -euo pipefail

QEMU_SOURCE_INPUT="${1:?Pass the checked-out devos50/qemu-ios source directory}"
UTM_SOURCE_INPUT="${2:?Pass the checked-out UTM source directory}"
APP_SOURCE="$(cd "${3:-$PWD}" && pwd)"
QEMU_SOURCE="$(cd "$QEMU_SOURCE_INPUT" && pwd)"
UTM_SOURCE="$(cd "$APP_SOURCE/$UTM_SOURCE_INPUT" && pwd)"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
OUTPUT="$PWD/build/ipod-engine"
NAME=IPodEngine
MINIMUM=17.0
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
  --cc="clang -target arm64-apple-ios$MINIMUM -isysroot $SDK" \
  --cxx="clang++ -target arm64-apple-ios$MINIMUM -isysroot $SDK" \
  --cpu=aarch64 \
  --target-list=arm-softmmu \
  --without-default-devices --with-devices-arm=ipod \
  --without-default-features \
  --enable-system --enable-tcg --enable-pixman --enable-slirp \
  --with-coroutine=ucontext \
  --disable-pie --disable-werror \
  --extra-cflags="-include sys/mount.h -I$DEPS/include" \
  --extra-ldflags="-L$DEPS/lib -lucontext -lcrypto"

ninja -j"${NCPU:-4}" qemu-system-arm-unsigned

# QEMU's own link step, with these instead of its main().
cat > exports.txt <<'EOF'
_qemu_init
_qemu_main_loop
_qemu_cleanup
_qemu_system_shutdown_request
_qemu_ios_use_code_memory
_qemu_ios_free_memory
_qemu_ios_bridge_attach
_qemu_ios_bridge_detach
_qemu_ios_display_sequence
_qemu_ios_display_copy
_qemu_ios_send_touch
_qemu_ios_send_button
_qemu_ios_set_paused
EOF
eval "LINK=($(ninja -t commands qemu-system-arm-unsigned | tail -n 1))"
ARGUMENTS=()
skip=0
for argument in "${LINK[@]}"; do
  case "$skip$argument" in
    1*) skip=0 ;;
    0-o) skip=1 ;;
    0*system_main.c.o | 0-pie | 0-Wl,-pie) ;;
    *) ARGUMENTS+=("$argument") ;;
  esac
done
"${ARGUMENTS[@]}" -dynamiclib -o "$NAME" -install_name "@rpath/$NAME.framework/$NAME" \
  -Wl,-exported_symbols_list,exports.txt

bash "$APP_SOURCE/engine/make-framework.sh" "$PWD/$NAME" "$MINIMUM" "$OUTPUT"
cp "$QEMU_SOURCE/COPYING" "$OUTPUT/"
