#!/bin/bash
# Usage: pictures.sh <UITest.app> <output folder>
# Takes pictures of the pages in the simulator, without anything in the app and with some iOS versions.
set -euo pipefail
APP="$1"
OUT="$2"
mkdir -p "$OUT"

picture() {  # <name> <device> <arguments for the app>...
    local name="$1" device="$2"
    shift 2
    xcrun simctl terminate "$device" test.ui > /dev/null 2>&1 || true
    xcrun simctl launch "$device" test.ui "$@" > /dev/null
    sleep 4
    xcrun simctl io "$device" screenshot "$OUT/$name.png" > /dev/null 2>&1
}

for kind in iPhone iPad; do
    device="$(xcrun simctl list devices available -j | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
print([d["udid"] for system in sorted(devices) if ".iOS-" in system for d in devices[system]
       if d["name"].startswith(sys.argv[1])][-1])' "$kind")"
    xcrun simctl bootstatus "$device" -b > /dev/null
    xcrun simctl status_bar "$device" override --time 9:41 || true
    xcrun simctl install "$device" "$APP"
    picture "$kind-1-empty" "$device"
    picture "$kind-8-jit" "$device" -jit 1 -jitMethod builtIn
    picture "$kind-9-jit-pair" "$device" -jit 1 -jitMethod builtIn -canPair 1
    picture "$kind-10-jit-stikdebug" "$device" -jit 1 -jitMethod stikDebug
    files="$(xcrun simctl get_app_container "$device" test.ui data)/Documents"
    for id in n81ap-10B500 n90ap-10B329 k48ap-7B500; do
        mkdir -p "$files/Devices/$id/base"
        echo '{}' > "$files/Devices/$id/base/device.lock.json"
    done
    mkdir -p "$files/QEMUFiles/nand/cs0"
    touch "$files/QEMUFiles/bootrom_240_4" "$files/QEMUFiles/nor.bin"
    export SIMCTL_CHILD_UI_TEST_JIT=1
    picture "$kind-2-home" "$device"
    picture "$kind-3-versions" "$device" -page 1
    picture "$kind-4-version" "$device" -page 1 -expanded 2
    picture "$kind-5-devices" "$device" -page 1 -order device
    picture "$kind-6-device" "$device" -page 1 -order device -expanded m68ap
    picture "$kind-7-settings" "$device" -page 2
    unset SIMCTL_CHILD_UI_TEST_JIT
    xcrun simctl shutdown "$device"
done
