#!/usr/bin/env python3
"""Check Linux-built Darwin packages with the target-aware LLVM tools."""
from pathlib import Path
import re
import subprocess
import sys


def require(ok, path, detail):
    if not ok:
        raise ValueError(f"{path}: {detail}")


def inspect(path, prefix, *, library=False):
    headers = subprocess.check_output(["llvm-readobj", "--file-headers", path], text=True)
    formats = re.findall(r"^Format: (.*)$", headers, re.M)
    require(formats and set(formats) == {"Mach-O arm64"}, path, "expected only Mach-O arm64")
    if path.suffix == ".a":
        # GNU ar can contain valid Mach-O members while its "/" symbol index
        # is unreadable by Apple ld. LLVM's Darwin writer emits __.SYMDEF.
        with path.open("rb") as archive:
            header = archive.read(80)
        require(header.startswith(b"!<arch>\n#1/") and header[68:].startswith(b"__.SYMDEF"),
                path, "expected a Darwin archive index")
        return
    info = subprocess.check_output(["llvm-objdump", "--macho", "--private-headers", path], text=True)
    for field, expected in (("platform", "macos"), ("minos", "13.0"), ("sdk", "26.5")):
        require(re.findall(rf"^ +{field} +(\S+)$", info, re.M) == [expected], path, f"expected {field} {expected}")
    require("cmd LC_CODE_SIGNATURE" in info, path, "missing code signature record")
    if not library:
        require(path.stat().st_mode & 0o111 and "cmd LC_MAIN" in info, path, "missing executable entry point")

    deps = set()
    for cmd, name in re.findall(r"cmd (LC_\w+_DYLIB)\s+cmdsize \d+\s+name (.+?) \(offset", info):
        if name.startswith(("/usr/lib/", "/System/Library/")) and cmd != "LC_ID_DYLIB":
            continue
        local = prefix / "lib" / Path(name).name
        require(name == f"/opt/{prefix.name}/lib/{local.name}" and local.is_file(), path, f"bad library path {name}")
        if cmd == "LC_ID_DYLIB":
            require(library and local.samefile(path), path, f"incorrect install name {name}")
        else:
            deps.add(local.resolve())
    if library:
        require("cmd LC_ID_DYLIB" in info, path, "missing install name")
    return deps


def check(prefix, smoke):
    libs = {"aws-lc": ["ssl", "crypto"], "sqlite": ["sqlite3"], "zstd": ["zstd"], "zlib-ng": ["z-ng"]}
    lib = prefix / "lib"
    for link in prefix.rglob("*"):
        if link.is_symlink():
            require(link.resolve(strict=True).is_relative_to(prefix), link, "symlink escapes package")
    expected = {(lib / f"lib{name}.dylib").resolve(strict=True) for name in libs[prefix.name]}
    for path in expected:
        deps = inspect(path, prefix, library=True)
        if path == (lib / "libssl.dylib").resolve():
            require((lib / "libcrypto.dylib").resolve() in deps, path, "missing libcrypto dependency")
    require(expected <= inspect(smoke, prefix), smoke, "consumer did not link packaged dylibs")
    if prefix.name in ("sqlite", "zstd"):
        inspect(lib / f"lib{libs[prefix.name][0]}.a", prefix)
    programs = {"aws-lc": ["bssl", "openssl"], "sqlite": ["sqlite3"], "zstd": ["zstd"], "zlib-ng": []}
    for name in programs[prefix.name]:
        path = prefix / "bin" / name
        deps = inspect(path, prefix)
        if name == "sqlite3":
            require(expected <= deps, path, "CLI does not use packaged SQLite")
    print(f"Verified {prefix.name} arm64 Darwin libraries, tools and consumer link")


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve(), Path(sys.argv[2]))
