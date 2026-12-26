#!/usr/bin/env python3
"""Packs programs for the guest into a file that no signing tool takes for a program.

Usage: make-tools.py <output.json> <program>...
"""
import base64
import json
import pathlib
import sys

if len(sys.argv) < 3:
    sys.exit(__doc__)
programs = {path.name: base64.b64encode(path.read_bytes()).decode() for path in map(pathlib.Path, sys.argv[2:])}
pathlib.Path(sys.argv[1]).write_text(json.dumps(programs))
