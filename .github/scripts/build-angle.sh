#!/usr/bin/env bash
# Build ANGLE, Google's OpenGL ES, which draws what the guest draws with OpenGL ES.
# Usage: .github/scripts/build-angle.sh <ios|linux> <checkout-directory> <output-directory>
#
# LightTouch names the version, in build-support/dependencies.json of samhenrigold/lighttouchmac. iPhones and iPads get
# one framework that draws with Metal. The build for Linux is for tests, and draws with Vulkan.
set -euo pipefail

PLATFORM="${1:?Pass ios or linux}"
mkdir -p "${2:?Pass a directory for the source}" "${3:?Pass an output directory}"
CHECKOUT="$(cd "$2" && pwd)"
OUTPUT="$(cd "$3" && pwd)"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ANGLE=3d5feae4378fee3404431223d908446041348761
DEPOT_TOOLS=9cb87e7cca51147a3b8f39033e561736f8460652
MINIMUM=17.0
NINJA="$(command -v ninja)"  # before the one of depot_tools hides it

fetch() { # <directory> <url> <commit>
  git init -q "$1"
  git -C "$1" fetch -q --depth 1 "$2" "$3"
  git -C "$1" checkout -q --detach FETCH_HEAD
}
fetch "$CHECKOUT/angle" https://chromium.googlesource.com/angle/angle "$ANGLE"
fetch "$CHECKOUT/depot_tools" https://chromium.googlesource.com/chromium/tools/depot_tools.git "$DEPOT_TOOLS"
cat > "$CHECKOUT/.gclient" <<'EOF'
solutions=[{"name":"angle","url":"https://chromium.googlesource.com/angle/angle","managed":False,"custom_deps":{},"custom_vars":{"checkout_angle_cl_deps":False,"checkout_angle_dawn_deps":False,"checkout_angle_internal":False,"checkout_angle_restricted_traces":False,"checkout_angle_mesa":False,"download_remoteexec_cfg":False}}]
EOF
cd "$CHECKOUT"
export PATH="$CHECKOUT/depot_tools:$PATH" DEPOT_TOOLS_UPDATE=0
gclient sync --shallow --no-history -j6
cd angle

ARGS='is_debug=false is_component_build=false symbol_level=0 angle_enable_gl=false angle_enable_null=false'
ARGS+=' angle_build_tests=false angle_build_all=false angle_has_frame_capture=false angle_enable_perfetto=false'
ARGS+=' angle_has_astc_encoder=false use_remoteexec=false use_siso=false clang_use_chrome_plugins=false'
case "$PLATFORM" in
  ios)
    GN=buildtools/mac/gn
    ARGS+=" target_os=\"ios\" target_cpu=\"arm64\" target_environment=\"device\" ios_deployment_target=\"$MINIMUM\""
    ARGS+=' ios_enable_code_signing=false angle_enable_metal=true angle_enable_vulkan=false'
    ;;
  linux)
    GN=buildtools/linux64/gn
    ARGS+=' target_cpu="x64" angle_enable_vulkan=true angle_enable_swiftshader=false'
    ARGS+=' angle_enable_vulkan_validation_layers=false angle_use_x11=false angle_use_wayland=false'
    ;;
  *) echo "unknown platform: $PLATFORM" >&2; exit 1 ;;
esac
"$GN" gen out/app --args="$ARGS"
"$NINJA" -C out/app libGLESv2 | tail -n 5

mkdir -p "$OUTPUT/licenses"
cp -R include "$OUTPUT/include"
cp LICENSE "$OUTPUT/licenses/LICENSE.ANGLE"
cp third_party/abseil-cpp/LICENSE "$OUTPUT/licenses/LICENSE.abseil-cpp"
cp third_party/zlib/LICENSE "$OUTPUT/licenses/LICENSE.zlib"
if [ "$PLATFORM" = linux ]; then
  strip -o "$OUTPUT/libGLESv2.so" out/app/libGLESv2.so
  ls -l "$OUTPUT"
  exit
fi
cp out/app/libGLESv2.framework/libGLESv2 "$OUTPUT/ANGLE"
xcrun strip -x "$OUTPUT/ANGLE"
xcrun install_name_tool -id @rpath/ANGLE.framework/ANGLE "$OUTPUT/ANGLE"
xcrun otool -L "$OUTPUT/ANGLE"
xcrun nm -gU "$OUTPUT/ANGLE" | grep -E ' _(EGL_GetPlatformDisplayEXT|EGL_CreateContext|EGL_GetProcAddress|glDrawArrays|glOrthof)$'
bash "$HERE/../../engine/make-framework.sh" "$OUTPUT/ANGLE" "$MINIMUM" "$OUTPUT"
