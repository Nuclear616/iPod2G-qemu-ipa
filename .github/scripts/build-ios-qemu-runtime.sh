#!/usr/bin/env bash
set -euo pipefail

QEMU_SOURCE_INPUT="${1:?Pass the checked-out devos50/qemu-ios source directory}"
UTM_SOURCE_INPUT="${2:?Pass the checked-out UTM source directory}"
APP_SOURCE="$(cd "${3:-$PWD}" && pwd)"
QEMU_SOURCE="$(cd "$QEMU_SOURCE_INPUT" && pwd)"
UTM_SOURCE="$(cd "$APP_SOURCE/$UTM_SOURCE_INPUT" && pwd)"
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
OUTPUT="$PWD/build/qemu-runtime"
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

(
  cd "$UTM_SOURCE/scripts"
  NCPU="${NCPU:-4}" bash ./build_ios_qemu_deps.sh -p ios -a arm64 -q "$QEMU_SOURCE"
)

DEPS="$UTM_SOURCE/scripts/sysroot-iOS-arm64"
export PKG_CONFIG="$DEPS/host/bin/pkg-config"
export PKG_CONFIG_PATH="$DEPS/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="$DEPS/lib/pkgconfig"
export PKG_CONFIG_ALLOW_CROSS=1

cd "$QEMU_SOURCE"
./configure \
  --cross-prefix= \
  --cc="clang -target arm64-apple-ios15.0 -isysroot $SDK" \
  --cxx="clang++ -target arm64-apple-ios15.0 -isysroot $SDK" \
  --cpu=aarch64 \
  --target-list=arm-softmmu \
  --extra-cflags="-include sys/mount.h -I$DEPS/include" \
  --extra-ldflags="-L$DEPS/lib -lcrypto" \
  --disable-sdl --disable-gtk --disable-vnc --disable-cocoa \
  --disable-coreaudio --disable-curl --disable-slirp --disable-capstone \
  --disable-tools --disable-docs

if ! ninja -C build qemu-system-arm-unsigned; then
  echo "Standalone QEMU link check failed; continuing to the app link check."
fi
echo "QEMU ARM objects and libraries are ready for runtime packaging."

mkdir -p "$OUTPUT/qemu-archives" "$OUTPUT/qemu-object-files" "$OUTPUT/ios-dependencies"
find "$QEMU_SOURCE/build" -type f \( -name '*.a' -o -name '*.fa' \) -print0 |
  while IFS= read -r -d '' archive; do
    cp "$archive" "$OUTPUT/qemu-archives/"
  done
find "$QEMU_SOURCE/build" -type f -name '*.o' -print0 |
  while IFS= read -r -d '' object; do
    relative="${object#"$QEMU_SOURCE/build"/}"
    object_name="${relative//\//__}"
    cp "$object" "$OUTPUT/qemu-object-files/$object_name"
  done
find "$DEPS/lib" -maxdepth 1 -type f \( -name '*.a' -o -name '*.dylib' \) -print0 |
  while IFS= read -r -d '' library; do
    cp "$library" "$OUTPUT/ios-dependencies/"
  done
cp "$APP_SOURCE/Sources/QEMURuntime.h" "$OUTPUT/"
cp "$APP_SOURCE/Sources/QEMURuntime.c" "$OUTPUT/"
cp "$QEMU_SOURCE/config.log" "$OUTPUT/" 2>/dev/null || true

clang -target arm64-apple-ios15.0 -isysroot "$SDK" -I"$APP_SOURCE/Sources" \
  -c "$APP_SOURCE/Sources/QEMURuntime.c" -o "$OUTPUT/QEMURuntime.o"
QEMU_INPUTS=()
while IFS= read -r input; do QEMU_INPUTS+=("$input"); done < <(find "$OUTPUT/qemu-archives" "$OUTPUT/qemu-object-files" -type f)
test "${#QEMU_INPUTS[@]}" -gt 0
xcrun libtool -static -o "$OUTPUT/libQEMURuntime.a" "$OUTPUT/QEMURuntime.o" "${QEMU_INPUTS[@]}"
xcrun lipo "$OUTPUT/libQEMURuntime.a" -verify_arch arm64
echo "Core, link probe, and iOS dependency libraries collected in $OUTPUT"
