#!/usr/bin/env bash
# Build the libraries that the engines need, for iOS. CI caches the result.
# Usage: build-ios-sysroot.sh <qemu-source-directory> <utm-source-directory>
set -euo pipefail

QEMU_SOURCE="$(cd "${1:?Pass a QEMU source directory}" && pwd)"
UTM_SOURCE="$(cd "${2:?Pass the checked-out UTM source directory}" && pwd)"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
DEPS="$UTM_SOURCE/scripts/sysroot-iOS-arm64"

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
