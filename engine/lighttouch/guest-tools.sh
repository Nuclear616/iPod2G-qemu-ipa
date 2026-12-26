#!/usr/bin/env bash
# Build what iOS 4 and later need once, before their first start: it_keybag of
# LightTouch, which makes the keys of the guest's data protection.
# Usage: engine/lighttouch/guest-tools.sh <qemu-source-directory> <output-directory>
#
# LightTouch links it with the iPhone SDKs of 2010. Only the names of the
# functions that it calls matter, so a stub with those names does here.
#
# The iPhone 5 (A6, N42AP) also needs a handful of restore helpers; they are
# built best-effort at the end, so a failure there leaves the tools the other
# devices need in place rather than failing the build.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
CONTRIB="$(cd "${1:?Pass the checked-out samhenrigold/qemu-ios source directory}" && pwd)/contrib"
mkdir -p "${2:?Pass an output directory}"
OUTPUT="$(cd "$2" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/sdk/usr/lib"
ln -s "$(xcrun --sdk iphoneos --show-sdk-path)/usr/include" "$WORK/sdk/usr/include"
export ARMV6_SDK="$WORK/sdk"
export TMPDIR="$WORK"
RESOURCES="$(xcrun clang -print-resource-dir)/include"

build() { # <architecture> <output name> [compiler flags...]
  export GUEST_ARCH="$1"
  local name="$2" object="$WORK/$2.o"
  shift 2
  . "$CONTRIB/armv6-toolchain/armv6.sh"
  cc6 "$CONTRIB/it-keybag/it_keybag.c" "$object" -isystem "$RESOURCES" -D_FORTIFY_SOURCE=0 "$@"
  {
    echo '--- !tapi-tbd'
    echo 'tbd-version: 4'
    echo 'targets: [ armv7-ios ]'
    echo "install-name: '/usr/lib/libSystem.B.dylib'"
    echo 'exports:'
    echo '  - targets: [ armv7-ios ]'
    echo "    symbols: [ $(xcrun nm -u "$object" | awk '{ print $NF }' | sort -u | paste -sd, - | sed 's/,/, /g'), dyld_stub_binder ]"
    echo '...'
  } > "$WORK/sdk/usr/lib/libSystem.tbd"
  cat "$WORK/sdk/usr/lib/libSystem.tbd"
  link6 -execute "$OUTPUT/$name" "$object"
  ldid -S "$OUTPUT/$name"
  file "$OUTPUT/$name"
}

build armv7 it_keybag
# The iPod touch 2G has one volume, with the data in /private/var.
build armv6 it_keybag-armv6 \
  '-DDATA_DEV="/dev/disk0s1"' '-DDATA_MNT="/mnt1"' '-DDATA_DIR="/mnt1/private/var"'

# The iPhone 5 (A6, N42AP) restore helpers. Its root is read-only and its
# sandbox lets the agent run only from the system volume, so its preparation
# bakes these armv7 tools into the image: the restore initializer and its
# MobileGestalt worker (contrib/it-restore), the launchd cache template that
# the iOS 8+ jobs fill (contrib/launchd-cache), the proxy, trust and httpget
# helpers (contrib/it-proxy), the guest agent (contrib/it-agent) and AppSync
# (contrib/appsync). The upstream recipes reach the private frameworks through
# dlopen, so one libSystem stub with the names they call does for the link, the
# same as it_keybag above. This whole section is best-effort: if a recipe fails
# the other devices still get the tools built above.
build_iphone5_tools() {
  export GUEST_ARCH=armv7
  . "$CONTRIB/armv6-toolchain/armv6.sh"

  # A private SDK for these recipes: the iPhone headers that the it_keybag SDK
  # already points at, plus the compiler's own headers (stdbool.h and friends),
  # which -nostdinc hides and the recipes expect the SDK to carry. Kept apart
  # from the it_keybag SDK so that build above is untouched.
  local sdk="$WORK/sdk-iphone5" entry base
  mkdir -p "$sdk/usr/lib" "$sdk/usr/include"
  for entry in "$WORK/sdk/usr/include"/*; do
    ln -sfn "$entry" "$sdk/usr/include/$(basename "$entry")"
  done
  for entry in "$RESOURCES"/*.h; do
    base="$(basename "$entry")"
    [ -e "$sdk/usr/include/$base" ] || ln -s "$entry" "$sdk/usr/include/$base"
  done
  # The recipes read the SDK by these names; the one stub serves every slice.
  export ARMV6_SDK="$sdk" IPOD_SDK="$sdk" IPAD_SDK="$sdk" LDID=ldid

  # This repository's own, which finishes the installations of Cydia.
  mkdir -p "$CONTRIB/it-packages"
  cp "$HERE/guest/it_packages.c" "$HERE/guest/iconv.c" "$CONTRIB/it-packages/"

  local sources=(
    it-packages/it_packages.c it-packages/iconv.c
    it-restore/restore.c it-restore/data.c it-restore/mobilegestalt-parent.c
    it-restore/mobilegestalt-worker.c it-proxy/itproxy.c it-proxy/httpget.c
    it-proxy/ittrust.c it-agent/it_agent.c it-agent/it_typein.c
    launchd-cache/cache-marker.c appsync/launcher.c armv6-toolchain/crt1old.c
  )
  # One libSystem.tbd with every name these tools resolve against libSystem. The
  # recipes compile fortified, so the sources are compiled both with and without
  # _FORTIFY_SOURCE and the names unioned, to carry the *_chk variants too.
  : > "$WORK/a6.syms"
  local source
  collect() { # extra compiler flags for this pass
    for source in "${sources[@]}"; do
      if cc6 "$CONTRIB/$source" "$WORK/a6-sym.o" -isystem "$RESOURCES" "$@" 2>/dev/null; then
        xcrun nm -u "$WORK/a6-sym.o" | awk '{ print $NF }' >> "$WORK/a6.syms"
      fi
      rm -f "$WORK/a6-sym.o"
    done
  }
  # The recipes compile some sources with defines that pull in extra calls
  # (readlink behind A6_PREPARED_DATA_SEED, for one); pass them too so those
  # names are collected. A define a source ignores does no harm.
  local defines=(
    -DIT_INITIAL_PREPARE=1 '-DA6_PREPARED_DATA_SEED="/usr/local/share/qemu/data-seed"'
    -DUSE_CRT1OLD
  )
  collect -D_FORTIFY_SOURCE=0
  collect
  collect -D_FORTIFY_SOURCE=0 "${defines[@]}"
  collect "${defines[@]}"
  local names
  names="$(sort -u "$WORK/a6.syms" | paste -sd, - | sed 's/,/, /g')"
  [ -z "$names" ] || names="$names, "
  {
    echo '--- !tapi-tbd'
    echo 'tbd-version: 4'
    echo 'targets: [ armv7-ios ]'
    echo "install-name: '/usr/lib/libSystem.B.dylib'"
    echo 'exports:'
    echo '  - targets: [ armv7-ios ]'
    echo "    symbols: [ ${names}dyld_stub_binder ]"
    echo '...'
  } > "$sdk/usr/lib/libSystem.tbd"

  local failed=()
  recipe() { # <contrib directory> [build.sh arguments...]
    if ! bash "$CONTRIB/$1/build.sh" "${@:2}" >"$WORK/$1.log" 2>&1; then
      echo "guest-tools: the iPhone 5 recipe $1 did not build" >&2
      sed 's/^/  '"$1"': /' "$WORK/$1.log" >&2 || true
      failed+=("$1")
      return 1
    fi
  }
  take() { cp -p "$@" "$OUTPUT/" || true; }
  # Report a directly-built recipe that failed (its && chain short-circuited).
  missed() { # <name> <log>
    echo "guest-tools: the iPhone 5 recipe $1 did not build" >&2
    sed 's/^/  '"$1"': /' "$2" >&2 || true
    failed+=("$1")
  }

  recipe it-restore "$WORK/it-restore" && take "$WORK/it-restore/it_initialize" "$WORK/it-restore/it_mobilegestalt"
  local p="$WORK/packages"
  mkdir -p "$p"
  if { cc6 "$CONTRIB/armv6-toolchain/crt1old.c" "$p/start.o" -D_FORTIFY_SOURCE=0 &&
       cc6 "$CONTRIB/it-packages/it_packages.c" "$p/it_packages.o" -D_FORTIFY_SOURCE=0 &&
       link6 -execute "$p/it_packages" "$p/it_packages.o" "$p/start.o" -e _start &&
       ldid "-S$CONTRIB/it-restore/entitlements.plist" "$p/it_packages" &&
       cc6 "$CONTRIB/it-packages/iconv.c" "$p/iconv.o" -D_FORTIFY_SOURCE=0 &&
       link6 -dylib "$p/libiconv.2.dylib" "$p/iconv.o" -install_name /usr/lib/libiconv.2.dylib \
         -compatibility_version 7.0.0 -current_version 7.0.0 -not_for_dyld_shared_cache &&
       ldid -S "$p/libiconv.2.dylib"
     } >"$WORK/it-packages.log" 2>&1
  then take "$p/it_packages" "$p/libiconv.2.dylib"
  else missed it-packages "$WORK/it-packages.log"
  fi
  recipe launchd-cache "$OUTPUT/launchd-cache-template" || true
  recipe it-agent && take "$CONTRIB/it-agent/it_agent"

  # it-proxy and appsync: build only what the iPhone 5 bakes in, directly. Their
  # build.sh scripts also make 2.x-dyld and fat slices that the stub cannot link
  # (the 2.x httpget has lazy binds; appsync's fortified build clashes with its
  # own memcpy prototype), and set -eu would abort them before the armv7 output.
  # A && chain fails fast, and the if captures it.
  local d="$CONTRIB/it-proxy" o="$WORK/proxy"
  mkdir -p "$o"
  # The armv7 proxy, trust and httpget, entered through crt1old's _start.
  if { cc6 "$CONTRIB/armv6-toolchain/crt1old.c" "$o/start.o" &&
       cc6 "$d/httpget.c" "$o/httpget.o" &&
       link6 -execute "$o/httpget-armv7" "$o/httpget.o" "$o/start.o" -e _start &&
       ldid -S "$o/httpget-armv7" &&
       cc6 "$d/itproxy.c" "$o/itproxy.o" -DUSE_CRT1OLD &&
       link6 -execute "$o/itproxy-armv7" "$o/itproxy.o" "$o/start.o" -e _start &&
       ldid -S "$o/itproxy-armv7" &&
       cc6 "$d/ittrust.c" "$o/ittrust.o" -DUSE_CRT1OLD &&
       link6 -execute "$o/ittrust-armv7" "$o/ittrust.o" "$o/start.o" -e _start &&
       ldid -S"$d/ittrust.entitlements" "$o/ittrust-armv7"
     } >"$WORK/it-proxy.log" 2>&1
  then take "$o/httpget-armv7" "$o/itproxy-armv7" "$o/ittrust-armv7"
  else missed it-proxy "$WORK/it-proxy.log"
  fi

  # AppSync as a single armv7 dylib: fortify off so appsync.c's own memcpy
  # prototype does not clash with the fortified builtin; dynamic_lookup binds
  # the MIS, CF/Sec and objc symbols in the host at load. appsync-launch is the
  # armv7 launcher (launcher.c, its own naked _start, entered at __start): 9.0's
  # launchd filters the job's DYLD_INSERT_LIBRARIES, so it sets it and execs the
  # installation service. Both land in usr/lib and usr/libexec on the device.
  mkdir -p "$WORK/appsync"
  # -not_for_dyld_shared_cache: the macOS 15 linker refuses dynamic_lookup on a
  # dylib it deems shared-cache eligible; this opts out, as its own error says.
  if { cc6 "$CONTRIB/appsync/appsync.c" "$WORK/appsync/appsync.o" -D_FORTIFY_SOURCE=0 &&
       link6 -dylib "$WORK/appsync/libappsync.dylib" "$WORK/appsync/appsync.o" \
         -install_name /usr/lib/libappsync.dylib -undefined dynamic_lookup \
         -not_for_dyld_shared_cache &&
       ldid -S "$WORK/appsync/libappsync.dylib" &&
       cc6 "$CONTRIB/appsync/launcher.c" "$WORK/appsync/appsync-launch.o" &&
       link6 -execute "$WORK/appsync/appsync-launch" "$WORK/appsync/appsync-launch.o" -e __start &&
       ldid -S "$WORK/appsync/appsync-launch"
     } >"$WORK/appsync.log" 2>&1
  then take "$WORK/appsync/libappsync.dylib" "$WORK/appsync/appsync-launch"
  else missed appsync "$WORK/appsync.log"
  fi

  if [ "${#failed[@]}" -eq 0 ]; then
    echo "guest-tools: built the iPhone 5 helpers"
  else
    echo "guest-tools: the iPhone 5 helpers are incomplete (${failed[*]} did not build)" >&2
  fi
}
build_iphone5_tools || echo "guest-tools: the iPhone 5 helpers were skipped" >&2
