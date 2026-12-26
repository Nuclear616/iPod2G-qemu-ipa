#!/usr/bin/env python3
"""Makes Sources/SupportedDevices.json from the catalog of Light Touch.

Usage: make-device-list.py <firmware-catalog.json> <output.json>

The catalog is LightTouchMac/Resources/firmware-catalog.json in
https://github.com/samhenrigold/LightTouchMac. The app shows this list. What it needs to set
a device up comes from make-catalog.py.
"""
import importlib
import json
import sys
from urllib.parse import urlsplit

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
# These were set up and started with this app's files, see engine/lighttouch/test
TRIED = {"n72ap-5H11a", "n18ap-7E18", "n88ap-7E18", "n45ap-4B1", "m68ap-1A543a", "k48ap-7B500",
         "n81ap-10B500", "n72ap-8C148", "n90ap-10B329", "n90ap-11D257",
         "n42ap-13A344", "n42ap-13G36"}


def setup(entry):
    """How the app gets the firmware, or None if it cannot set this version up."""
    source = entry["source"]
    # iOS 10 does not get through its setup in this app yet. The other engine has the iPod's 2.1.1.
    if source["kind"] != "ipsw" or STATUS[entry["status"]] == "planned" or entry["id"] in ("n42ap-14G61", "n72ap-5F138"):
        return None
    # Only Apple itself may offer it for download. For others, the app asks for the file.
    host = urlsplit(source["url"]).hostname
    return "download" if host.endswith(".apple.com") else "file"


def order(entry):
    return [int(part) for part in entry["version"].split(".")], entry["released"], entry["build"]


def main(catalog_path, output_path):
    with open(catalog_path) as file:
        catalog = json.load(file)
    importlib.import_module("make-catalog").add_more(catalog)
    entries = catalog["entries"]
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
            if setup(entry):
                version |= {"id": entry["id"], "setup": setup(entry), "size": entry["source"]["bytes"]}
            if entry["id"] in TRIED:
                version["tried"] = True
            versions.append(version)
        devices.append({"board": board, "name": name, "versions": versions})
    with open(output_path, "w") as file:
        json.dump(devices, file, indent=1)
        file.write("\n")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
