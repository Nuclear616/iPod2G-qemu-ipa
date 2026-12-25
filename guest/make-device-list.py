#!/usr/bin/env python3
"""Makes Sources/SupportedDevices.json from the catalog of Light Touch.

Usage: make-device-list.py <firmware-catalog.json> <output.json>

The catalog is LightTouchMac/Resources/firmware-catalog.json in
https://github.com/samhenrigold/LightTouchMac. The app only shows this list, so it has
none of the addresses and keys.
"""
import json
import sys

NAMES = {
    "m68ap": "iPhone",
    "n88ap": "iPhone 3GS",
    "n90ap": "iPhone 4",
    "n42ap": "iPhone 5",
    "n45ap": "iPod touch (1st generation)",
    "n72ap": "iPod touch (2nd generation)",
    "n18ap": "iPod touch (3rd generation)",
    "n81ap": "iPod touch (4th generation)",
    "k48ap": "iPad",
}
# What Light Touch says about a version, and what the app calls it
STATUS = {"available": "runs", "experimental": "runs", "untested": "untested", "coming_soon": "planned"}


def order(entry):
    return [int(part) for part in entry["version"].split(".")], entry["released"], entry["build"]


def main(catalog_path, output_path):
    with open(catalog_path) as file:
        entries = json.load(file)["entries"]
    unknown = {entry["board"] for entry in entries} - set(NAMES)
    if unknown:
        sys.exit(f"no name for {', '.join(sorted(unknown))}")
    devices = []
    for board, name in NAMES.items():
        versions = []
        for entry in sorted((e for e in entries if e["board"] == board), key=order):
            version = {"version": entry["version"], "build": entry["build"], "status": STATUS[entry["status"]]}
            if "prerelease" in entry:
                number = entry.get("prerelease_number")
                version["prerelease"] = entry["prerelease"] + (f" {number}" if number else "")
            versions.append(version)
        devices.append({"board": board, "name": name, "versions": versions})
    with open(output_path, "w") as file:
        json.dump(devices, file, indent=1)
        file.write("\n")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
