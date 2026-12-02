#!/usr/bin/env python3
"""A provider release requires every target, even after a matrix failure."""
from pathlib import Path
import sys


def verify(root, name, version):
    root = Path(root)
    expected = {f"pulumi-plugin-{name}-{version}-{p}.tar.zst"
                for p in ("linux-x64", "linux-arm64", "darwin-arm64")}
    actual = {p.name for p in root.glob("*.tar.zst") if p.stat().st_size > 0}
    if actual != expected:
        raise ValueError(f"provider {name}: incomplete release; missing={expected - actual}, extra={actual - expected}")


if __name__ == "__main__":
    verify(*sys.argv[1:])
