#!/usr/bin/env python3
"""Verify that every release a resolved stack needs is publicly usable."""
import json
import os
from pathlib import Path
import subprocess
import sys
from urllib.parse import quote


def required_tags(manifest):
    tags = set()
    for line in manifest.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        _, product, version = line.split()
        if product == "k3s":
            if not version.startswith("v"):
                raise ValueError(f"invalid k3s stack version: {line}")
            tags.add(f"k3s/{version}")
            tags.add(f"k3s-system/{version}")
            tags.add(f"oci-k3s-upgrade/{version.replace('+', '-')}")
        elif product.startswith("oci-"):
            # The manifest carries the original registry tag; release tags
            # add one v prefix even for upstream tags such as 0.61.0-... .
            tags.add(f"{product}/v{version.removeprefix('v')}")
        else:
            raise ValueError(f"unsupported stack product: {product}")
    if not tags:
        raise ValueError("stack manifest contains no dependencies")
    return sorted(tags)


def verify(manifest, repo):
    for tag in required_tags(manifest):
        result = subprocess.run(["gh", "api", f"repos/{repo}/releases/tags/{quote(tag, safe='')}"],
                                check=True, capture_output=True, text=True)
        release = json.loads(result.stdout)
        if release.get("draft") or not release.get("published_at"):
            raise ValueError(f"{tag}: dependency is not published")
        assets = {a["name"] for a in release.get("assets", []) if a.get("size", 0) > 0}
        if "SHA256SUMS.txt" not in assets or len(assets) < 2:
            raise ValueError(f"{tag}: dependency has no complete release assets")
        print(f"Verified stack dependency {tag}")


if __name__ == "__main__":
    verify(Path(sys.argv[1]).read_text(), os.environ["GITHUB_REPOSITORY"])
