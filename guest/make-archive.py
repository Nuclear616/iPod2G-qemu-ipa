#!/usr/bin/env python3
"""Packs a directory for the nand-install option of the emulator, with root as the owner.

Usage: make-archive.py <directory> <output.tar>

Only contains files, as the directories have to exist in the guest or get created.
"""
import os
import sys
import tarfile

source, output = sys.argv[1:]
with tarfile.open(output, "w", format=tarfile.USTAR_FORMAT) as archive:
    for directory, directories, files in os.walk(source):
        directories.sort()
        for name in sorted(files):
            path = os.path.join(directory, name)
            info = tarfile.TarInfo(os.path.relpath(path, source))
            info.size = os.path.getsize(path)
            info.mode = 0o755 if os.access(path, os.X_OK) else 0o644
            with open(path, "rb") as file:
                archive.addfile(info, file)
