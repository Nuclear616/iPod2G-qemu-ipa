#!/usr/bin/env python3
"""Packs Cydia and what it needs for the nand-install option of the emulator.

Usage: make-cydia.py <directory> <output.tar>
       make-cydia.py --pin <directory> <package>...   (print a list of packages)

Downloads the packages in cydia-packages.txt to the directory, unless they already are
there, and checks them against that list. Unpacks them like dpkg would, and describes
them to dpkg as installed, so that Cydia can update them.

None of their scripts can run here. The two that matter do when the iPod starts, as
Cydia then installs what is in its AutoInstall folder.
"""
import hashlib
import io
import lzma
import os
import sys
import tarfile
import urllib.request

SERVER = "https://cache.saurik.com/"
LIST = os.path.join(os.path.dirname(os.path.abspath(__file__)), "cydia-packages.txt")
DATABASE = "var/lib/dpkg/"
AUTO_INSTALL = "var/root/Media/Cydia/AutoInstall/"
INSTALL_AGAIN = ("cydia", "uikittools")
# Contains empty files in the places of the programs which mount the file system, for
# its script to replace with the actual ones
WITHOUT_FILES = ("firmware-sbin",)


def archive_members(data):
    """The files in an ar archive, which is what a package is."""
    if data[:8] != b"!<arch>\n":
        raise ValueError("not a package")
    offset = 8
    while offset < len(data):
        name = data[offset:offset + 16].decode().strip().rstrip("/")
        size = int(data[offset + 48:offset + 58])
        yield name, data[offset + 60:offset + 60 + size]
        offset += 60 + size + size % 2


def open_package(data):
    """The two tar archives in a package: about it, and its files."""
    found = {}
    for name, contents in archive_members(data):
        if name.endswith((".lzma", ".xz")):
            contents = lzma.decompress(contents)
        kind = name.split(".")[0]
        if kind in ("control", "data"):
            found[kind] = tarfile.open(fileobj=io.BytesIO(contents), mode="r:*")
    return found["control"], found["data"]


def clean(name):
    parts = [part for part in name.split("/") if part not in ("", ".")]
    if ".." in parts:
        raise ValueError(f"unexpected path {name}")
    return "/".join(parts)


def fetch(directory, name, digest):
    path = os.path.join(directory, os.path.basename(name))
    if not os.path.exists(path):
        with urllib.request.urlopen(SERVER + name, timeout=60) as response:
            data = response.read()
        with open(path, "wb") as file:
            file.write(data)
    with open(path, "rb") as file:
        data = file.read()
    if hashlib.sha256(data).hexdigest() != digest:
        sys.exit(f"{path} is not the expected package")
    return data


class Output:
    def __init__(self, path):
        self.tar = tarfile.open(path, "w", format=tarfile.USTAR_FORMAT)
        self.folders = set()

    def add(self, member, name, data=b""):
        if member.isdir():
            if name in self.folders:
                return
            self.folders.add(name)
        info = tarfile.TarInfo(name)
        info.type, info.mode = member.type, member.mode
        info.uid, info.gid, info.mtime = member.uid, member.gid, member.mtime
        info.linkname = clean(member.linkname) if member.islnk() else member.linkname
        info.size = len(data)
        self.tar.addfile(info, io.BytesIO(data))

    def add_file(self, name, data, mode=0o644):
        info = tarfile.TarInfo(name)
        info.mode, info.size = mode, len(data)
        self.tar.addfile(info, io.BytesIO(data))


def main(directory, output_path):
    os.makedirs(directory, exist_ok=True)
    output = Output(output_path)
    status = []
    with open(LIST) as file:
        packages = [line.split() for line in file if line.strip() and line[0] != "#"]
    for name, digest in packages:
        contents = fetch(directory, name, digest)
        control, data = open_package(contents)
        about = {clean(m.name): (m, control.extractfile(m).read()) for m in control if m.isfile()}
        text = about["control"][1].decode().strip("\n")
        package = text.split("Package:", 1)[1].split("\n", 1)[0].strip()

        if package in INSTALL_AGAIN:
            output.add_file(AUTO_INSTALL + os.path.basename(name), contents)

        paths = ["/."]
        for member in data:
            path = clean(member.name)
            if path:
                paths.append("/" + path)
                if package in WITHOUT_FILES:
                    continue
                output.add(member, path, data.extractfile(member).read() if member.isfile() else b"")
        info = DATABASE + "info/" + package + "."
        output.add_file(info + "list", "".join(path + "\n" for path in paths).encode())
        for kind, (member, script) in about.items():
            if kind != "control":
                output.add_file(info + kind, script, member.mode & 0o777)

        first, rest = text.split("\n", 1)
        entry = f"{first}\nStatus: install ok installed\n{rest}"
        if "conffiles" in about:
            entry += "\nConffiles:"
            for path in about["conffiles"][1].decode().split():
                original = data.extractfile(next(m for m in data if clean(m.name) == clean(path)))
                entry += f"\n {path} {hashlib.md5(original.read()).hexdigest()}"
        status.append(entry)
    output.add_file(DATABASE + "status", ("\n\n".join(status) + "\n\n").encode())
    output.add_file(DATABASE + "available", b"")
    output.tar.close()


if __name__ == "__main__":
    if len(sys.argv) > 3 and sys.argv[1] == "--pin":
        for name in sys.argv[3:]:
            with open(os.path.join(sys.argv[2], name), "rb") as file:
                print("debs/" + name, hashlib.sha256(file.read()).hexdigest())
    elif len(sys.argv) == 3:
        main(*sys.argv[1:])
    else:
        sys.exit(__doc__)
