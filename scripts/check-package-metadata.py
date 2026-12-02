#!/usr/bin/env python3
"""Reject build-directory references in shipped pkg-config/CMake metadata."""
from pathlib import Path
import sys


def check(root, work):
    forbidden = {str(Path(work).absolute()), str(Path(work).resolve())}
    for file in Path(root).rglob("*"):
        if file.is_file() and file.suffix in (".pc", ".cmake"):
            content = file.read_text()
            if any(path in content for path in forbidden):
                raise ValueError(f"{file}: installed metadata contains a build-machine path")


if __name__ == "__main__":
    check(*sys.argv[1:])
