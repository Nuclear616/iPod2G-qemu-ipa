#!/usr/bin/env python3
"""Packs Cydia and what it needs for the nand-install option of the emulator.

Usage: make-cydia.py <directory> <output.tar> <repair.tar>
       make-cydia.py --pin <directory> <package>...   (print a list of packages)

Downloads the packages in cydia-packages.txt to the directory, unless they already are
there, and checks them against that list. Unpacks them like dpkg would, and describes
them to dpkg as installed, so that Cydia can update them.

None of their scripts can run here. The two that matter do when the iPod starts, as
Cydia then installs what is in its AutoInstall folder.

Cydia is changed in two places, without which it does not start on iPhone OS 2, and not
after the emulator was closed at a bad time. It also gets a version above all others, as
it would replace itself with a version without these changes in a complete upgrade.

The second archive only has Cydia itself, to repair it where that already happened. It
leaves the list of installed packages alone.
"""
import gzip
import hashlib
import io
import lzma
import os
import struct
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

CYDIA_BINARY = "Applications/Cydia.app/Cydia"
CYDIA_START = 0x4000   # address of the first byte in the file
CYDIA_CHANGES = [
    # It passes -1 to uregex_matches() for the start of the text. The ICU library of
    # iPhone OS 2 does not know that yet, and Cydia then quits. 0 has the same meaning.
    (0x17258,
     "0010e0e3",             # mvn r1, #0
     "0010a0e3"),            # mov r1, #0
    # It quits if its metadata.cb0 is too short. The file starts as a hole, for which the
    # iPod keeps the actual size to itself for minutes, and the emulator can be gone by
    # then. So instead, do the same as for an empty file.
    (0x5b7f8,
     "44019fe500009fe7004090e57c2300eb44619fe5",
     "000094e5"              # ldr r0, [r4]
     "0010a0e3" "0020a0e3"   # mov r1, #0; mov r2, #0
     "b82300eb"              # bl _ftruncate
     "b5ffffea"),            # b 0x5b6e4
]
# Put before the version, this makes it newer than all without one
CYDIA_EPOCH = b"1:"
# Also keeps the installed version. This replaces a file that asked for 1.1.27, which
# would now be the one without the changes.
PREFERENCES = b"Package: cydia\nPin: release a=now\nPin-Priority: 1001\n"
# APT keeps what it read in these files, and Cydia hangs with files that were only written
# in part when the emulator closed. The iPod empties this folder when it starts.
APT_CACHE = (b'Dir::Cache::pkgcache "/tmp/cydia-pkgcache.bin";\n'
             b'Dir::Cache::srcpkgcache "/tmp/cydia-srcpkgcache.bin";\n')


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


def patch_cydia(program):
    """Makes the changes, and corrects the hashes of these pages in the signature."""
    program = bytearray(program)
    command = 28
    for _ in range(struct.unpack_from("<I", program, 16)[0]):
        kind, size, signature = struct.unpack_from("<III", program, command)
        if kind == 0x1d:   # LC_CODE_SIGNATURE
            break
        command += size
    else:
        raise ValueError("Cydia is not signed")
    for i in range(struct.unpack_from(">I", program, signature + 8)[0]):
        directory = signature + struct.unpack_from(">I", program, signature + 16 + i * 8)[0]
        if struct.unpack_from(">I", program, directory)[0] == 0xfade0c02:
            break
    else:
        raise ValueError("Cydia has an unknown signature")
    hashes, = struct.unpack_from(">I", program, directory + 16)
    limit, hash_size, hash_type, _, page_shift = struct.unpack_from(">IBBBB", program, directory + 32)
    if (hash_size, hash_type) != (20, 1):
        raise ValueError("Cydia has an unknown signature")
    for address, old, new in CYDIA_CHANGES:
        offset, old, new = address - CYDIA_START, bytes.fromhex(old), bytes.fromhex(new)
        if program[offset:offset + len(old)] != old:
            raise ValueError("this is a different Cydia")
        program[offset:offset + len(new)] = new
        for page in range(offset >> page_shift, (offset + len(new) - 1 >> page_shift) + 1):
            contents = program[page << page_shift:min((page + 1) << page_shift, limit)]
            slot = directory + hashes + page * hash_size
            program[slot:slot + hash_size] = hashlib.sha1(contents).digest()
    return bytes(program)


def patch_control(data):
    """The control archive of Cydia with the changed version."""
    result = io.BytesIO()
    with tarfile.open(fileobj=io.BytesIO(data)) as source, \
         gzip.GzipFile(fileobj=result, mode="wb", mtime=0) as packed, \
         tarfile.open(fileobj=packed, mode="w", format=tarfile.USTAR_FORMAT) as output:
        for member in source:
            contents = source.extractfile(member).read() if member.isfile() else b""
            if clean(member.name) == "control":
                before, version, after = contents.partition(b"\nVersion: ")
                if not version or after.split(b"\n")[0] != b"1.1.27":
                    raise ValueError("this is a different Cydia")
                contents = before + version + CYDIA_EPOCH + after
                member.size = len(contents)
            output.addfile(member, io.BytesIO(contents))
    return result.getvalue()


def patch_package(data):
    """The package of Cydia with the changed program and version."""
    result = [data[:8]]
    for name, contents in archive_members(data):
        if name == "control.tar.gz":
            contents = patch_control(contents)
        elif name.startswith("data."):
            if not name.endswith(".lzma"):
                raise ValueError("this is a different Cydia")
            tar = lzma.decompress(contents)
            with tarfile.open(fileobj=io.BytesIO(tar)) as files:
                member = next(m for m in files if clean(m.name) == CYDIA_BINARY)
            start, end = member.offset_data, member.offset_data + member.size
            contents = lzma.compress(tar[:start] + patch_cydia(tar[start:end]) + tar[end:],
                                     format=lzma.FORMAT_ALONE)
        result.append(f"{name:<16}{0:<12}{0:<6}{0:<6}{'100644':<8}{len(contents):<10}`\n".encode())
        result.append(contents + b"\n" * (len(contents) % 2))
    return b"".join(result)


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


def add_settings(output):
    output.add_file("etc/apt/preferences", PREFERENCES)
    output.add_file("etc/apt/apt.conf.d/cache", APT_CACHE)
    # Keeps Cydia from moving folders to another partition, as the iPod only has one
    output.add_file(".cydia_no_stash", b"")


def make_repair(contents, output_path):
    """Puts back the files, and leaves it to the package to correct the database."""
    output = Output(output_path)
    data = open_package(contents)[1]
    for member in data:
        path = clean(member.name)
        if path:
            output.add(member, path, data.extractfile(member).read() if member.isfile() else b"")
    output.add_file(AUTO_INSTALL + "cydia.deb", contents)
    add_settings(output)
    output.tar.close()


def main(directory, output_path, repair_path):
    os.makedirs(directory, exist_ok=True)
    output = Output(output_path)
    status = []
    with open(LIST) as file:
        packages = [line.split() for line in file if line.strip() and line[0] != "#"]
    for name, digest in packages:
        contents = fetch(directory, name, digest)
        if os.path.basename(name).startswith("cydia_"):
            contents = patch_package(contents)
            make_repair(contents, repair_path)
        control, data = open_package(contents)
        about = {clean(m.name): (m, control.extractfile(m).read()) for m in control if m.isfile()}
        text = about["control"][1].decode().strip("\n")
        package = text.split("Package:", 1)[1].split("\n", 1)[0].strip()

        if package in INSTALL_AGAIN:
            output.add_file(AUTO_INSTALL + package + ".deb", contents)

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
    add_settings(output)
    output.tar.close()


if __name__ == "__main__":
    if len(sys.argv) > 3 and sys.argv[1] == "--pin":
        for name in sys.argv[3:]:
            with open(os.path.join(sys.argv[2], name), "rb") as file:
                print("debs/" + name, hashlib.sha256(file.read()).hexdigest())
    elif len(sys.argv) == 4:
        main(*sys.argv[1:])
    else:
        sys.exit(__doc__)
