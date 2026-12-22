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
python3 - "$QEMU_SOURCE/tcg/region.c" <<'PY'
import pathlib, sys
path = pathlib.Path(sys.argv[1])
source = path.read_text()
marker = "#ifdef CONFIG_DARWIN\n#include <mach/mach.h>\n"
declarations = """#ifdef CONFIG_DARWIN
#include <mach/mach.h>
#ifdef QEMU_STIKJIT
extern bool qemu_ios_stikjit_requires_universal(void);
extern bool qemu_ios_stikjit_debugger_attached(void);
extern void *JIT26PrepareRegion(void *, size_t);
extern void JIT26Detach(void);
#endif
"""
if marker not in source:
    raise SystemExit("Could not find Darwin JIT allocator declarations")
source = source.replace(marker, declarations, 1)
old = "    buf_rw = (mach_vm_address_t)region.start_aligned;\n    buf_rx = 0;\n"
new = """    buf_rw = (mach_vm_address_t)region.start_aligned;
#ifdef QEMU_STIKJIT
    if (qemu_ios_stikjit_requires_universal()) {
        if (!qemu_ios_stikjit_debugger_attached()) {
            error_setg(errp, "StikJIT debugger is not attached");
            munmap((void *)buf_rw, size);
            return -1;
        }
        buf_rx = (mach_vm_address_t)JIT26PrepareRegion((void *)buf_rw, size);
        if (!buf_rx) {
            error_setg(errp, "StikJIT could not prepare the QEMU JIT region");
            munmap((void *)buf_rw, size);
            return -1;
        }
        tcg_splitwx_diff = buf_rx - buf_rw;
        JIT26Detach();
        return PROT_READ | PROT_WRITE;
    }
#endif
    buf_rx = 0;
"""
if old not in source:
    raise SystemExit("Could not find Darwin split-WX allocation point")
source = source.replace(old, new, 1)
path.write_text(source)

machine_path = path.parents[1] / "hw/arm/ipod_touch_2g.c"
machine = machine_path.read_text()
key_anchor = "static void ipod_touch_key_event(void *opaque, int keycode)\n{"
if key_anchor not in machine:
    raise SystemExit("Could not find iPod key event handler")
machine = machine.replace(
    key_anchor,
    "static IPodTouchMultitouchState *qemu_ios_ipod_touch_input;\n\n" + key_anchor,
    1,
)
init_anchor = "static void ipod_touch_machine_init(MachineState *machine)\n{"
home_api = """void qemu_ios_ipod_touch_home_button(bool pressed)
{
    if (qemu_ios_ipod_touch_input) {
        ipod_touch_key_event(qemu_ios_ipod_touch_input,
                             pressed ? KEY_H_DOWN : KEY_H_UP);
    }
}

"""
if init_anchor not in machine:
    raise SystemExit("Could not find iPod machine initialization")
machine = machine.replace(init_anchor, home_api + init_anchor, 1)
register = "    qemu_add_kbd_event_handler(ipod_touch_key_event, spi4_state->mt);"
if register not in machine:
    raise SystemExit("Could not find QEMU input event registration")
machine = machine.replace(
    register,
    register + "\n    qemu_ios_ipod_touch_input = spi4_state->mt;",
    1,
)
machine_path.write_text(machine)
PY

./configure \
  --cross-prefix= \
  --cc="clang -target arm64-apple-ios15.0 -isysroot $SDK" \
  --cxx="clang++ -target arm64-apple-ios15.0 -isysroot $SDK" \
  --cpu=aarch64 \
  --target-list=arm-softmmu \
  --extra-cflags="-include sys/mount.h -DQEMU_STIKJIT -I$DEPS/include" \
  --extra-ldflags="-L$DEPS/lib -lcrypto" \
  --disable-sdl --disable-gtk --disable-vnc --disable-cocoa \
  --disable-coreaudio --disable-curl --disable-slirp --disable-capstone \
  --disable-tools --disable-docs

if ! ninja -C build qemu-system-arm-unsigned; then
  echo "Standalone QEMU link check failed; continuing to the app link check."
fi
echo "QEMU ARM objects and libraries are ready for runtime packaging."

mkdir -p "$OUTPUT/qemu-archives" "$OUTPUT/qemu-object-files" "$OUTPUT/ios-dependencies"
# Include QEMU static-library objects AND generated QAPI objects, which Meson
# places outside the fa.p directories (their *_lookup symbols are required).
find "$QEMU_SOURCE/build" -type f -name '*.o' -print0 |
  while IFS= read -r -d '' object; do
    relative="${object#"$QEMU_SOURCE/build"/}"
    # Filter Meson-generated libqemuutil stub objects: they collide with real
    # implementations collected from the other QEMU static libraries.
    case "$relative" in
      libqemuutil.a.p__stubs_*.c.o) continue ;;
    esac
    object_name="${relative//\//__}"
    cp "$object" "$OUTPUT/qemu-object-files/$object_name"
  done
find "$QEMU_SOURCE/build" -type f -name '*.a' -print0 |
  while IFS= read -r -d '' archive; do
    cp "$archive" "$OUTPUT/qemu-archives/"
  done
find "$DEPS/lib" -maxdepth 1 -type f \( -name '*.a' -o -name '*.dylib' \) -print0 |
  while IFS= read -r -d '' library; do
    cp "$library" "$OUTPUT/ios-dependencies/"
  done
cp "$APP_SOURCE/Sources/QEMURuntime.h" "$OUTPUT/"
cp "$APP_SOURCE/Sources/QEMURuntime.c" "$OUTPUT/"
cp "$QEMU_SOURCE/config.log" "$OUTPUT/" 2>/dev/null || true

QEMU_INPUTS=()
while IFS= read -r input; do QEMU_INPUTS+=("$input"); done < <(find "$OUTPUT/qemu-object-files" -type f)
test "${#QEMU_INPUTS[@]}" -gt 0
xcrun libtool -static -o "$OUTPUT/libQEMURuntime.a" "${QEMU_INPUTS[@]}"
xcrun lipo "$OUTPUT/libQEMURuntime.a" -verify_arch arm64
echo "Core, link probe, and iOS dependency libraries collected in $OUTPUT"
