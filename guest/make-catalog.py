#!/usr/bin/env python3
"""Makes the catalog that the app sets devices up from, out of the one of Light Touch.

Usage: make-catalog.py <firmware-catalog.json> <output.json>

Light Touch installs programs of its own in the guest. This app only has the one for OpenGL ES. iOS 7 cannot do
without it. Older versions draw their home screen themselves, and do so with every version of the app.
"""
import json
import sys

OPTIONS = {"guest_tools": False, "gles_shim": False, "ca_ogl": False, "appsync": False}


def main(catalog_path, output_path):
    with open(catalog_path) as file:
        catalog = json.load(file)
    # Only the firmware files themselves, not the archives in which others published betas
    entries = [entry for entry in catalog["entries"] if entry["source"]["kind"] == "ipsw"]
    for entry in entries:
        if entry["board"] == "k48ap":
            # The other way to start an iPad needs a program that patches iBoot, which cannot run on an iPhone.
            entry["recipe"]["boot"] = "kboot"
        options = entry["recipe"].setdefault("options", {})
        for name, value in OPTIONS.items():
            # A recipe refuses options that it does not know. It knows this one even where the catalog has none.
            if name in options or name == "guest_tools":
                options[name] = value
        if "ca_ogl" in options and int(entry["version"].split(".")[0]) >= 7:
            options["ca_ogl"] = True
    with open(output_path, "w") as file:
        json.dump(catalog | {"entries": entries}, file, separators=(",", ":"), sort_keys=True)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    main(*sys.argv[1:])
