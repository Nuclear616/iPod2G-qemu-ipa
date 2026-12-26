#!/bin/bash
# Usage: setup.sh <UITest.app> <catalog> <id>...
# Sets devices up in the simulator, with the firmware from Apple.
set -euo pipefail
APP="$1"
export SIMCTL_CHILD_UI_TEST_CATALOG="$(cd "$(dirname "$2")" && pwd)/$(basename "$2")"
shift 2
WORK="$(mktemp -d)"
export SIMCTL_CHILD_UI_TEST_BOOTROMS="$WORK/bootroms" SIMCTL_CHILD_UI_TEST_IPSW="$WORK/firmware.ipsw"
mkdir -p "$SIMCTL_CHILD_UI_TEST_BOOTROMS"
for file in n72ap_v1/bootrom_240_4 n45ap_v1/bootrom_s5l8900; do
    curl -fsSL -o "$SIMCTL_CHILD_UI_TEST_BOOTROMS/$(basename "$file")" \
        "https://github.com/devos50/qemu-ios/releases/download/$file"
done
device="$(xcrun simctl create SetupTest "iPhone 16")"
xcrun simctl bootstatus "$device" -b > /dev/null
xcrun simctl install "$device" "$APP"
failures=0
for id in "$@"; do
    curl -fsSL -o "$WORK/firmware.ipsw" "$(python3 -c '
import json, sys
entries = json.load(open(sys.argv[1]))["entries"]
print(next(e["source"]["url"] for e in entries if e["id"] == sys.argv[2]))' "$SIMCTL_CHILD_UI_TEST_CATALOG" "$id")"
    SIMCTL_CHILD_UI_TEST_SETUP="$id" xcrun simctl launch --console-pty --terminate-running-process \
        "$device" test.ui > "$WORK/log" 2>&1 || true
    grep -a "SETUP_TEST memory" "$WORK/log" || true
    if grep -a "SETUP_TEST ready" "$WORK/log" | cut -c1-200 && ! grep -aq "SETUP_TEST failed" "$WORK/log"; then
        echo "$id works"
    else
        echo "$id does not work:"
        tail -n 30 "$WORK/log"
        failures=$((failures + 1))
    fi
done
xcrun simctl delete "$device"
rm -rf "$WORK"
exit $((failures > 0))
