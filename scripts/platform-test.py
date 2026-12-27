#!/usr/bin/env python3
"""Offline platform regressions: CLI validation and OCI archive contents."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parent


class Platforms(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        self.env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}",
                        TEST_ROOT=str(self.root), GH_TOKEN="test")
        self.host("Linux", "x86_64")
        # Invalid requests must fail before invoking external tools or touching
        # an existing work directory. These stubs catch accidental side effects.
        for command in ("curl", "sudo", "brew", "gh", "npm", "npx"):
            self.stub(command, '#!/bin/sh\necho unexpected-tool >&2\nexit 79\n')

    def stub(self, name, text):
        path = self.bin / name
        path.write_text(text)
        path.chmod(0o755)

    def host(self, system, arch):
        self.stub("uname", f'#!/bin/sh\ncase "$1" in -s) echo {system};; -m) echo {arch};; esac\n')

    def run_script(self, script, args, **env):
        return subprocess.run(["sh", str(SCRIPTS / script), *args],
                              env=dict(self.env, **env), capture_output=True, text=True)

    def test_native_builds_reject_mislabeled_targets_before_side_effects(self):
        products = {
            "aws-lc": ("AWS_LC", ["1"]), "zlib-ng": ("ZLIB_NG", ["1"]),
            "zstd": ("ZSTD", ["1"]), "libgit2": ("LIBGIT2", ["1", "1"]),
            "postgres": ("POSTGRES", ["1"] * 4), "valkey": ("VALKEY", ["1", "1"]),
            "pebble": ("PEBBLE", ["1"]), "clickhouse": ("CLICKHOUSE", ["1"]),
            "typesense": ("TYPESENSE", ["1"]), "sqlite": ("SQLITE", ["3.54.1"]),
            "mysql": ("MYSQL", ["1"]), "bun-source": ("BUN", ["1.5.0"]), "chrome-for-testing": ("CFT", ["1"]),
            "playwright-browsers": ("PW_BROWSERS", ["1"]),
        }
        for product, (prefix, args) in products.items():
            script = f"{product}-{'repack' if product in ('mysql', 'chrome-for-testing', 'playwright-browsers') else 'build'}.sh"
            for target in ("linux-arm64", "darwin-arm64", "darwin-x64"):
                with self.subTest(product=product, target=target):
                    work = self.root / "work"
                    work.mkdir(exist_ok=True)
                    sentinel = work / "keep"
                    sentinel.write_text("untouched")
                    result = self.run_script(script, args, **{
                        f"{prefix}_PLATFORM": target, f"{prefix}_WORK": str(work)})
                    self.assertNotEqual(result.returncode, 0, result.stdout)
                    self.assertRegex(result.stderr, "does not match|supported native host|unsupported platform|Native build required")
                    self.assertNotIn("unexpected-tool", result.stderr)
                    self.assertEqual(sentinel.read_text(), "untouched")

    def test_native_host_mapping(self):
        for system, arch, target in (("Linux", "x86_64", "linux-x64"),
                                    ("Linux", "aarch64", "linux-arm64"),
                                    ("Darwin", "arm64", "darwin-arm64")):
            with self.subTest(target=target):
                self.host(system, arch)
                result = subprocess.run(["sh", "-ec", '. "$1"; native_platform; require_native_platform test "$2"',
                                         "sh", str(SCRIPTS / "lib.sh"), target],
                                        env=self.env, capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), target)
        self.host("Darwin", "x86_64")
        result = subprocess.run(["sh", "-ec", '. "$1"; native_platform', "sh", str(SCRIPTS / "lib.sh")],
                                env=self.env, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)

    def test_library_cross_build_is_limited_to_linux_arm64_for_apple_silicon(self):
        for system, arch, target, result in (
            ("Linux", "aarch64", "darwin-arm64", "cross"),
            ("Linux", "aarch64", "linux-arm64", "linux"),
            ("Linux", "x86_64", "linux-x64", "linux"),
            ("Darwin", "arm64", "darwin-arm64", "macos"),
            ("Linux", "aarch64", "darwin-x64", None),
            ("Linux", "x86_64", "darwin-arm64", None),
            ("Darwin", "arm64", "linux-arm64", None),
        ):
            with self.subTest(system=system, arch=arch, target=target):
                self.host(system, arch)
                probe = subprocess.run(
                    ["sh", "-ec", '. "$1"; library_build_os test "$2"', "sh", str(SCRIPTS / "lib.sh"), target],
                    env=self.env, capture_output=True, text=True)
                if result:
                    self.assertEqual(probe.returncode, 0, probe.stderr)
                    self.assertEqual(probe.stdout.strip(), result)
                else:
                    self.assertNotEqual(probe.returncode, 0)
        self.host("Linux", "aarch64")
        native = self.run_script("libgit2-build.sh", ["1", "1"], LIBGIT2_PLATFORM="darwin-arm64")
        self.assertIn("does not match", native.stderr)
        self.assertNotIn("unexpected-tool", native.stderr)

    def test_bun_source_rejects_intel_mac_before_side_effects(self):
        self.host("Darwin", "x86_64")
        for script, args in (("bun-source-build.sh", ["1.5.0", "prepare"]),
                             ("bun-source-bootstrap.sh", [])):
            with self.subTest(script=script):
                work = self.root / "bun-work"
                result = self.run_script(script, args, BUN_WORK=str(work), BUN_PLATFORM="darwin-x64")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("unsupported native host", result.stderr)
                self.assertNotIn("unexpected-tool", result.stderr)
                self.assertFalse(work.exists())

    @unittest.skipUnless(Path("/etc/os-release").exists(), "requires a Linux distro")
    def test_playwright_deps_rejects_wrong_distro_or_arch_label(self):
        if 'ID=ubuntu\n' not in Path("/etc/os-release").read_text():
            self.skipTest("requires Ubuntu")
        for target in ("ubuntu-0.0-x64", "ubuntu-26.04-arm64"):
            result = self.run_script("playwright-deps-repack.sh", ["1"], PW_DEPS_PLATFORM=target)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("does not match host", result.stderr)
            self.assertNotIn("unexpected-tool", result.stderr)

    def test_flatcar_zfs_defaults_to_native_arm64(self):
        self.host("Linux", "aarch64")
        result = self.run_script("flatcar-zfs-sysext-build.sh", ["1", "1"], GH_TOKEN="",
                                 FLATCAR_ZFS_PLATFORM="")
        # Stop at credentials: the ARM default passed the same-arch check.
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("GH_TOKEN must be set", result.stderr)
        self.assertNotIn("unexpected-tool", result.stderr)
        self.assertNotIn("cross-build", result.stderr)

    def fixture(self, platforms, *, single=False, config_platform=None):
        layout = self.root / "fixture"
        blobs = layout / "blobs" / "sha256"
        blobs.mkdir(parents=True)
        self.dropped = set()

        def blob(obj, media_type):
            data = json.dumps(obj).encode()
            digest = hashlib.sha256(data).hexdigest()
            (blobs / digest).write_bytes(data)
            return dict(mediaType=media_type, digest=f"sha256:{digest}", size=len(data))

        manifests = []
        for system, arch in platforms:
            config = dict(zip(("os", "architecture"), config_platform or (system, arch)))
            config_desc = blob(config, "application/vnd.oci.image.config.v1+json")
            manifest = dict(schemaVersion=2, config=config_desc, layers=[])
            desc = blob(manifest, "application/vnd.oci.image.manifest.v1+json")
            desc["platform"] = dict(os=system, architecture=arch)
            manifests.append(desc)
            if system != "linux" or arch not in ("amd64", "arm64"):
                self.dropped.update((desc["digest"].split(":")[1], config_desc["digest"].split(":")[1]))
        if single:
            top = manifests[0]
        else:
            top = blob(dict(schemaVersion=2, manifests=manifests), "application/vnd.oci.image.index.v1+json")
        (layout / "index.json").write_text(json.dumps(dict(schemaVersion=2, manifests=[top])))
        (layout / "oci-layout").write_text('{"imageLayoutVersion":"1.0.0"}')
        (self.root / "raw.json").write_bytes((blobs / top["digest"].split(":")[1]).read_bytes())
        (self.root / "config.json").write_text(json.dumps(config))
        self.stub("skopeo", '''#!/usr/bin/env python3
import hashlib, json, os, pathlib, shutil, sys
r = pathlib.Path(os.environ["TEST_ROOT"])
a = sys.argv[1:]
pinned = "docker://registry.test/image@sha256:" + hashlib.sha256((r / "raw.json").read_bytes() + b"\\n").hexdigest()
if a == ["copy", "--help"]:
    print("comma-separated" if os.environ.get("MODERN", "1") == "1" else "old skopeo")
elif a[:2] == ["inspect", "--config"]:
    assert a[2] == pinned, "config read resolved the mutable tag again"
    print((r / "config.json").read_text())
elif a[:2] == ["inspect", "--raw"]:
    print((r / "raw.json").read_text())
elif a[0] == "copy":
    assert a[-2] == pinned, "copy resolved the mutable tag again"
    (r / "copy.json").write_text(json.dumps(a))
    shutil.copytree(r / "fixture", a[-1][4:].rsplit(":", 1)[0])
else:
    sys.exit(79)
''')

    def test_oci_keeps_only_supported_arches_and_garbage_collects(self):
        self.fixture([("linux", "amd64"), ("linux", "arm64"), ("linux", "arm"),
                      ("linux", "ppc64le"), ("linux", "s390x"), ("windows", "amd64"),
                      ("unknown", "unknown")])
        for modern in ("1", "0"):
            with self.subTest(modern=modern):
                work = self.root / f"work-{modern}"
                result = self.run_script("oci-mirror.sh", ["test", "registry.test/image:v1"],
                                         OCI_WORK=str(work), MODERN=modern)
                self.assertEqual(result.returncode, 0, result.stderr)
                args = json.loads((self.root / "copy.json").read_text())
                if modern == "1":
                    self.assertEqual(args[1:3], ["--multi-arch", "linux/amd64,linux/arm64"])
                else:
                    self.assertEqual(args[1], "--all")
                # Inspect the packed artifact, not just intermediate state.
                unpack = self.root / f"unpack-{modern}"
                unpack.mkdir()
                subprocess.run(["tar", "--zstd", "-xf", str(work / "out/oci-test-1-oci.tar.zst"),
                                "-C", str(unpack)], check=True)
                layout = unpack / "oci-test-1"
                desc = json.loads((layout / "index.json").read_text())["manifests"][0]
                blobs = layout / "blobs/sha256"
                top_data = (blobs / desc["digest"].split(":")[1]).read_bytes()
                self.assertEqual(desc["size"], len(top_data))
                self.assertEqual(desc["digest"], "sha256:" + hashlib.sha256(top_data).hexdigest())
                kept = json.loads(top_data)["manifests"]
                self.assertEqual([d["platform"] for d in kept],
                                 [dict(os="linux", architecture=a) for a in ("amd64", "arm64")])
                self.assertFalse(self.dropped & {p.name for p in blobs.iterdir()})

    def test_oci_rejects_index_without_supported_platforms_before_copy(self):
        self.fixture([("linux", "arm"), ("windows", "amd64")])
        result = self.run_script("oci-mirror.sh", ["test", "registry.test/image:v1"],
                                 OCI_WORK=str(self.root / "work"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no supported Linux platforms", result.stderr)
        self.assertFalse((self.root / "copy.json").exists())

    def test_oci_single_manifest_checks_actual_config(self):
        self.fixture([("linux", "arm64")], single=True)
        for platform in (("linux", "arm64"), ("linux", "amd64"), ("linux", "arm"), ("windows", "amd64")):
            with self.subTest(platform=platform):
                (self.root / "config.json").write_text(json.dumps(dict(zip(("os", "architecture"), platform))))
                result = self.run_script("oci-mirror.sh", ["test", "registry.test/image:v1"],
                                         OCI_WORK=str(self.root / "work"))
                if platform[0] == "linux" and platform[1] in ("amd64", "arm64"):
                    self.assertEqual(result.returncode, 0, result.stderr)
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("unsupported single-image platform", result.stderr)

    def test_oci_rejects_unsupported_config_behind_supported_descriptor(self):
        self.fixture([("linux", "amd64")], config_platform=("linux", "arm"))
        result = self.run_script("oci-mirror.sh", ["test", "registry.test/image:v1"],
                                 OCI_WORK=str(self.root / "work"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unsupported image config platform", result.stderr)
        self.assertFalse(list((self.root / "work/out").glob("*.tar.zst")))


if __name__ == "__main__":
    unittest.main()
