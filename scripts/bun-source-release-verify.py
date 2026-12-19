#!/usr/bin/env python3
"""Fail closed unless release artifacts cover all three matching source targets."""
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
platforms = ("linux-x64", "linux-aarch64", "darwin-aarch64")
identity = None
for platform in platforms:
    p = json.loads((root / f"bun-{platform}-provenance.json").read_text())
    assert p["recipe"] == "r3", f"Unexpected recipe revision: {platform}"
    assert p["platform"] == platform, f"Wrong target: {platform}"
    assert p["sourceCommit"] == p["buildRevision"], f"Wrong source revision: {platform}"
    assert p["sourceRegressionPassed"] is True, f"Source regression gate missing: {platform}"
    assert p["removalMetadataVerified"] is True, f"Missing feature verification: {platform}"
    current = (p["sourceCommit"], p["sourcePatchSHA256"], p["sourceReference"], p["remove"])
    if identity is None:
        identity = current
    assert current == identity, "Platform builds do not use identical source, patch and removal profile"
    archives = list(root.glob(f"bun-*-{platform}.tar.zst"))
    assert len(archives) == 1, f"Expected exactly one archive for {platform}"
    assert p["nativeValidation"] == "passed", f"Target was not natively validated: {platform}"
    assert p["nativeValidationPlatform"] == platform
    assert p["nativeValidationRevision"] == p["sourceCommit"]
    if platform == "darwin-aarch64":
        assert p["nativeSignature"] == "verified", "ARM64 macOS signature was not verified"
assert len(list(root.glob("*.tar.zst"))) == 3, "Unexpected extra release archives"
print("Three matching source platforms passed native validation gates")
