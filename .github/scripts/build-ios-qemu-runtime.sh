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

# Reuse UTM's tested iOS cross-build helpers, while building only dependencies
# required by the N72AP ARM softmmu target.
python3 - "$UTM_SOURCE/scripts/build_dependencies.sh" "$UTM_SOURCE/scripts/build_ios_qemu_deps.sh" <<'PY'
import pathlib, re, sys
source = pathlib.Path(sys.argv[1]).read_text()
target = pathlib.Path(sys.argv[2])
source = re.sub(
    r"check_env \(\) \{.*?\n\}",
    """check_env () {
    for program in brew python3 meson cmake msgfmt glib-mkenums glib-compile-resources xcrun otool install_name_tool bison; do
        command -v "$program" >/dev/null 2>&1 || { echo "Required build tool missing: $program" >&2; exit 1; }
    done
    for module in six pyparsing distutils yaml distlib mako; do
        python_module_test "$module" >/dev/null 2>&1 || { echo "Required Python module missing: $module" >&2; exit 1; }
    done
}""",
    source,
    count=1,
    flags=re.S,
)
source = re.sub(
    r"download_all \(\) \{.*?\n\}",
    """download_all () {
    [ -d "$BUILD_DIR" ] || mkdir -p "$BUILD_DIR"
    download $PKG_CONFIG_SRC
    download $FFI_SRC
    download $ICONV_SRC
    download $GLIB_SRC
    download $PIXMAN_SRC
    download $OPENSSL_SRC
    download $SLIRP_SRC
    clone $LIBUCONTEXT_REPO $LIBUCONTEXT_COMMIT
}""",
    source,
    count=1,
    flags=re.S,
)
source = re.sub(
    r"build_qemu_dependencies \(\) \{.*?\n\}",
    """build_qemu_dependencies () {
    build $FFI_SRC --disable-shared --enable-static
    build $ICONV_SRC --disable-shared --enable-static
    meson_build $GLIB_SRC -Dtests=false -Ddtrace=disabled -Ddefault_library=static
    build $PIXMAN_SRC --disable-shared --enable-static
    build_openssl $OPENSSL_SRC no-shared
    meson_darwin_build $SLIRP_SRC -Ddefault_library=static
    meson_build $LIBUCONTEXT_REPO -Ddefault_library=static -Dfreestanding=true
}""",
    source,
    count=1,
    flags=re.S,
)
marker = 'if [ -z "$REBUILD" ]; then\n    download_all\nfi\n'
index = source.rfind(marker)
if index < 0:
    raise SystemExit("Could not find the pinned UTM build-script entry point")
source = source[:index] + """if [ -z "$REBUILD" ]; then
    download_all
fi
echo "${GREEN}Preparing iOS dependency sysroot${NC}"
rm -rf "$PREFIX/"*
rm -f "$BUILD_DIR"/meson*.cross "$BUILD_DIR/cross.cmake"
mkdir -p "$PREFIX/Frameworks"
copy_private_headers
build_pkg_config
build_qemu_dependencies
echo "${GREEN}iOS QEMU dependencies built${NC}"
touch "$BUILD_DIR/BUILD_SUCCESS"
"""
target.write_text(source)
PY

# The sysroot takes most of the build time and rarely changes, so CI caches it.
if [[ -f "$DEPS/.complete" ]]; then
  echo "Reusing the iOS dependency sysroot in $DEPS"
else
  (
    cd "$UTM_SOURCE/scripts"
    NCPU="${NCPU:-4}" bash ./build_ios_qemu_deps.sh -p ios -a arm64 -q "$QEMU_SOURCE"
  )
  # For the secure connections of the guest, each of which has its own thread.
  MBEDTLS_SOURCE="$PWD/build/mbedtls"
  rm -rf "$MBEDTLS_SOURCE"
  git clone --quiet --depth 1 --branch v2.28.10 https://github.com/Mbed-TLS/mbedtls "$MBEDTLS_SOURCE"
  test "$(git -C "$MBEDTLS_SOURCE" rev-parse HEAD)" = 2fc8413bfcb51354c8e679141b17b3f1a5942561
  (
    cd "$MBEDTLS_SOURCE"
    python3 scripts/config.py set MBEDTLS_THREADING_C
    python3 scripts/config.py set MBEDTLS_THREADING_PTHREAD
    make -j"${NCPU:-4}" -C library static \
      CC="clang -target arm64-apple-ios15.0 -isysroot $SDK" CFLAGS="-O2" AR="xcrun ar" RL="xcrun ranlib"
    cp library/*.a "$DEPS/lib/"
    cp -R include/mbedtls include/psa "$DEPS/include/"
  )
  touch "$DEPS/.complete"
fi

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
