#!/usr/bin/env python3
"""Offline regressions for checksum, publication, and package metadata bugs."""
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPTS = Path(__file__).resolve().parent
sys.dont_write_bytecode = True


def module(name):
    spec = importlib.util.spec_from_file_location(name, SCRIPTS / f"{name}.py")
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


class Releases(unittest.TestCase):
    def test_darwin_static_archive_requires_apple_index_and_arm64_members(self):
        checker = module("check-darwin-library")
        archive = self.root / "libzstd.a"
        with patch.object(checker.subprocess, "check_output", return_value="Format: Mach-O arm64\n") as read:
            archive.write_bytes(b"!<arch>\n/".ljust(68))
            with self.assertRaisesRegex(ValueError, "Darwin archive index"):
                checker.inspect(archive, self.root)
            archive.write_bytes(b"!<arch>\n#1/12".ljust(68) + b"__.SYMDEF")
            checker.inspect(archive, self.root)
            read.return_value += "Format: elf64-littleaarch64\n"
            with self.assertRaisesRegex(ValueError, "Mach-O arm64"):
                checker.inspect(archive, self.root)

    def test_darwin_install_name_and_metadata(self):
        checker = module("check-darwin-library")
        prefix = self.root / "zstd"
        lib = prefix / "lib/libzstd.1.dylib"
        lib.parent.mkdir(parents=True)
        lib.touch()
        info = ("  platform macos\n  minos 13.0\n  sdk 26.5\n  cmd LC_CODE_SIGNATURE\n"
                "  cmd LC_ID_DYLIB\n  cmdsize 56\n  name /opt/zstd/lib/libzstd.1.dylib (offset 24)\n")
        for original, replacement in (("13.0", "14.0"), ("macos", "ios"), ("26.5", "13.0"),
                                      ("LC_CODE_SIGNATURE", "LC_UUID"), ("/opt/zstd/lib", "@rpath")):
            with self.subTest(field=original), patch.object(
                checker.subprocess, "check_output",
                side_effect=["Format: Mach-O arm64\n", info.replace(original, replacement)]
            ), self.assertRaises(ValueError):
                checker.inspect(lib, prefix, library=True)

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        # Pin the release ref: CI checks out refs/pull/<n>/merge, which the
        # main-only publish gate rejects. Keep GITHUB_SHA unset so tests also
        # cover the local (no provenance pin) path.
        self.env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}",
                        TEST_ROOT=str(self.root), GH_TOKEN="test", GITHUB_REPOSITORY="test/repo",
                        GITHUB_REF="refs/heads/main", GITHUB_SHA="")
        self.stub("gh", '''#!/usr/bin/env python3
import json, os, pathlib, subprocess, sys
r = pathlib.Path(os.environ["TEST_ROOT"])
a = sys.argv[1:]
with (r / "gh.log").open("a") as f: f.write(json.dumps(a) + "\\n")
if a[0] == "api":
    data = (r / "release.json").read_text()
    if "--jq" in a:
        sys.exit(subprocess.run(["jq", "-r", a[a.index("--jq") + 1]], input=data, text=True).returncode)
    print(data)
elif a[:2] == ["release", "view"]:
    sys.exit(1 if os.environ.get("NEW_RELEASE") else 0)
elif a[:2] == ["release", "upload"] and os.environ.get("FAIL_UPLOAD"):
    sys.exit(1)
''')

    def stub(self, name, text):
        file = self.bin / name
        file.write_text(text)
        file.chmod(0o755)

    def run_script(self, script, args=(), **env):
        return subprocess.run(["sh", str(SCRIPTS / script), *args], input="release notes\n",
                              env=dict(self.env, **env), capture_output=True, text=True)

    def log(self):
        return [json.loads(line) for line in (self.root / "gh.log").read_text().splitlines()]

    def k3s_fixture(self):
        downloads = self.root / "downloads"
        downloads.mkdir()
        names = ("k3s", "k3s-arm64", "k3s-airgap-images-amd64.tar.zst",
                 "k3s-airgap-images-arm64.tar.zst", "k3s-images.txt")
        assets = []
        for name in (*names, "install.sh"):
            data = name.encode()
            (downloads / name).write_bytes(data)
            assets.append(dict(name=name, digest="sha256:" + hashlib.sha256(data).hexdigest()))
        for arch in ("amd64", "arm64"):
            entries = [a for a in assets[:4] if ("arm64" in a["name"]) == (arch == "arm64")]
            (downloads / f"sha256sum-{arch}.txt").write_text(
                "".join(a["digest"][7:] + "  " + a["name"] + "\n" for a in entries))
        (self.root / "release.json").write_text(json.dumps(dict(assets=assets)))
        self.stub("curl", '''#!/usr/bin/env python3
import os, pathlib, shutil, sys
a = sys.argv[1:]
r = pathlib.Path(os.environ["TEST_ROOT"])
with (r / "downloads.log").open("a") as f: f.write(a[-1].rsplit("/", 1)[1] + "\\n")
shutil.copyfile(r / "downloads" / a[-1].rsplit("/", 1)[1], a[a.index("-o") + 1])
''')

    def test_k3s_rejects_missing_disagreeing_and_malformed_checksums(self):
        self.k3s_fixture()
        metadata = (self.root / "release.json").read_text()
        manifest = self.root / "downloads/sha256sum-amd64.txt"
        good_sums = manifest.read_text()
        for failure in ("both-missing", "manifest-missing", "github-missing", "disagree", "malformed", "missing-asset"):
            with self.subTest(failure=failure):
                release = json.loads(metadata)
                manifest.write_text(good_sums)
                if failure in ("both-missing", "manifest-missing"):
                    manifest.write_text("")
                if failure in ("both-missing", "github-missing"):
                    release["assets"][0]["digest"] = None
                if failure == "disagree":
                    release["assets"][0]["digest"] = "sha256:" + "f" * 64
                if failure == "malformed":
                    release["assets"][0]["digest"] = "invalid"
                if failure == "missing-asset":
                    release["assets"].pop(0)
                (self.root / "release.json").write_text(json.dumps(release))
                result = self.run_script("k3s-mirror.sh", ["1.2.3+k3s1"], K3S_WORK=str(self.root / "work"))
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertEqual(list((self.root / "work/out").iterdir()), [])

    def test_k3s_checks_payload_and_accepts_matching_sources(self):
        self.k3s_fixture()
        result = self.run_script("k3s-mirror.sh", ["1.2.3+k3s1"], K3S_WORK=str(self.root / "work"))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(list((self.root / "work/out").iterdir())), 6)
        (self.root / "downloads/k3s").write_text("tampered")
        result = self.run_script("k3s-mirror.sh", ["1.2.3+k3s1"], K3S_WORK=str(self.root / "work"))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("checksum mismatch", result.stderr)
        self.assertFalse((self.root / "work/out/install.sh").exists())

    def test_discovery_excludes_abandoned_drafts(self):
        releases = [dict(tag_name="draft/v1", draft=True, published_at=None),
                    dict(tag_name="public/v1", draft=False, published_at="2026-11-01"),
                    dict(tag_name="unpublished/v1", draft=False, published_at=None)]
        (self.root / "release.json").write_text(json.dumps(releases))
        result = subprocess.run(["sh", "-ec", '. "$1"; published_release_tags test/repo',
                                 "sh", str(SCRIPTS / "lib.sh")],
                                env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "public/v1\n")

    def publish(self, **env):
        assets = self.root / "assets"
        assets.mkdir(exist_ok=True)
        (assets / "payload.tar.zst").write_text("payload")
        return self.run_script("publish-release.sh", ["test/v1", "title", str(assets)], **env)

    def test_new_release_is_draft_until_uploads_finish(self):
        result = self.publish(NEW_RELEASE="1")
        self.assertEqual(result.returncode, 0, result.stderr)
        create = next(args for args in self.log() if args[:2] == ["release", "create"])
        self.assertIn("--draft", create)
        self.assertIn("--draft=false", self.log()[-1])

    def test_existing_draft_is_published_after_success(self):
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("--draft=false", self.log()[-1])
        self.assertEqual(self.log()[1][:2], ["release", "upload"])

    def test_upload_failure_never_publishes_draft(self):
        result = self.publish(FAIL_UPLOAD="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any("--draft=false" in args for args in self.log()))

    def test_publish_refuses_non_main_ci_refs(self):
        result = self.publish(GITHUB_REF="refs/pull/42/merge")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("refusing to publish from refs/pull/42/merge", result.stderr)
        self.assertFalse((self.root / "gh.log").exists())

    def test_provider_release_requires_all_targets(self):
        checker = module("verify-provider-assets")
        for target in ("linux-x64", "linux-arm64"):
            (self.root / f"pulumi-plugin-test-1-{target}.tar.zst").write_text("payload")
        with self.assertRaises(ValueError):
            checker.verify(self.root, "test", "1")
        (self.root / "pulumi-plugin-test-1-darwin-arm64.tar.zst").write_text("payload")
        checker.verify(self.root, "test", "1")

    def test_stack_verifies_implicit_k3s_dependencies_and_deduplicates(self):
        stacks = module("verify-stack-releases")
        manifest = "gcp k3s v1.2.3+k3s1\noci k3s v1.2.3+k3s1\ngcp oci-test v2\n"
        self.assertEqual(stacks.required_tags(manifest), ["k3s-system/v1.2.3+k3s1", "k3s/v1.2.3+k3s1",
                                                        "oci-k3s-upgrade/v1.2.3-k3s1", "oci-test/v2"])
        self.assertEqual(stacks.required_tags("gcp oci-vector 0.61.0-distroless-libc\n"),
                         ["oci-vector/v0.61.0-distroless-libc"])
        release = dict(draft=False, published_at="2026-11-01",
                       assets=[dict(name="SHA256SUMS.txt", size=1), dict(name="payload", size=1)])
        with patch.object(stacks.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, json.dumps(release))) as call:
            stacks.verify(manifest, "test/repo")
            self.assertEqual(call.call_count, 4)
        for bad in (dict(release, draft=True), dict(release, published_at=None), dict(release, assets=[])):
            with patch.object(stacks.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, json.dumps(bad))):
                with self.assertRaises(ValueError):
                    stacks.verify(manifest, "test/repo")

    def test_real_cmake_destdir_metadata_and_leak_detection(self):
        src = self.root / "source"
        src.mkdir()
        (src / "fixture.pc.in").write_text("prefix=@CMAKE_INSTALL_PREFIX@\nName: fixture\nDescription: fixture\nVersion: 1\nLibs: -L${prefix}/lib -lfixture\n")
        (src / "CMakeLists.txt").write_text('''cmake_minimum_required(VERSION 3.20)
project(fixture NONE)
configure_file(fixture.pc.in fixture.pc @ONLY)
install(FILES "${CMAKE_CURRENT_BINARY_DIR}/fixture.pc" DESTINATION lib/pkgconfig)
''')
        subprocess.run(["cmake", "-S", str(src), "-B", str(self.root / "build"), "-DCMAKE_INSTALL_PREFIX=/opt/fixture"],
                       check=True, capture_output=True)
        stage = self.root / "stage"
        subprocess.run(["cmake", "--install", str(self.root / "build")], env=dict(self.env, DESTDIR=str(stage)),
                       check=True, capture_output=True)
        checker = module("check-package-metadata")
        checker.check(stage, self.root)
        result = subprocess.run(["pkg-config", "--dont-define-prefix", "--variable=prefix", "fixture"],
                                env=dict(self.env, PKG_CONFIG_LIBDIR=str(stage / "opt/fixture/lib/pkgconfig")),
                                check=True, capture_output=True, text=True)
        self.assertEqual(result.stdout.strip(), "/opt/fixture")
        (stage / "bad.cmake").write_text(f'include("{self.root}/build/hidden.cmake")')
        with self.assertRaises(ValueError):
            checker.check(stage, self.root)

    def test_extension_index_uses_base_and_new_modules(self):
        base = self.root / "base"
        extension = self.root / "extension"
        (base / "kernel").mkdir(parents=True)
        (extension / "extra/zfs").mkdir(parents=True)
        (base / "kernel/base.ko").touch()
        (base / "modules.dep").write_text("kernel/base.ko:\n")
        (base / "modules.builtin").write_text("builtin-preserved\n")
        (extension / "extra/zfs/zfs.ko").touch()
        (extension / "modules.builtin").write_text("incomplete\n")
        self.stub("depmod", '''#!/bin/sh
set -eu
d="$2/lib/modules/$3"
test -f "$d/kernel/base.ko"
test -f "$d/extra/zfs/zfs.ko"
grep -q builtin-preserved "$d/modules.builtin"
printf 'kernel/base.ko:\\nextra/zfs/zfs.ko: kernel/base.ko\\n' >"$d/modules.dep"
''')
        self.stub("modprobe", '#!/bin/sh\necho "insmod /fixture/extra/zfs/zfs.ko"\n')
        result = self.run_script("build-module-indexes.sh", [str(base), str(extension), str(self.root / "combined"), "1"])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("kernel/base.ko", (extension / "modules.dep").read_text())
        self.assertEqual((extension / "modules.builtin").read_text(), "builtin-preserved\n")
        self.assertFalse((extension / "kernel").exists(), "base modules must not be repackaged")

    def test_playwright_deps_plan_excludes_base_packages(self):
        self.stub("apt-get", '''#!/bin/sh
set -eu
[ "$1" = -s ]
[ "$2" = -o ]
case "$3" in Dir::State::status=*) ;; *) exit 2 ;; esac
[ "$4" = install ]
cat <<'EOF'
NOTE: This is only a simulation!
Inst playwright-lib (1.0 ubuntu [amd64])
Inst libfoo1 (1.0 ubuntu [amd64])
Inst libbar2 (1.0 ubuntu [amd64])
Inst libc6 [2.0] (2.1 ubuntu [amd64])
Conf libfoo1 (1.0 ubuntu [amd64])
EOF
''')
        self.stub("apt-cache", '''#!/bin/sh
set -eu
[ "$1" = show ]
case "$2" in
libc6) printf 'Package: %s\\nEssential: yes\\nPriority: required\\n' "$2" ;;
libprovider1) printf 'Package: %s\\nPriority: standard\\n' "$2" ;;
*) printf 'Package: %s\\nPriority: optional\\n' "$2" ;;
esac
''')
        result = subprocess.run(
            ["sh", "-ec", '. "$1"; apt_install_plan /dev/null playwright-lib',
             "sh", str(SCRIPTS / "lib.sh")],
            env=self.env, capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.split(),
                         ["libbar2", "libc6", "libfoo1", "playwright-lib"])
        for package, expected in (("libc6", 0), ("libprovider1", 0), ("libfoo1", 1)):
            result = subprocess.run(
                ["sh", "-ec", '. "$1"; apt_base_package "$2"',
                 "sh", str(SCRIPTS / "lib.sh"), package],
                env=self.env, capture_output=True, text=True)
            self.assertEqual(result.returncode, expected, result.stderr)

    def run_lib(self, expr, stdin=""):
        return subprocess.run(
            ["sh", "-ec", f'. "$1"; {expr}', "sh", str(SCRIPTS / "lib.sh")],
            input=stdin, env=self.env, capture_output=True, text=True)

    def test_glibc_floor_rejects_newer_requirements(self):
        tree = self.root / "tree"
        tree.mkdir()
        (tree / "binary").write_bytes(b"\x7fELF\x02\x01\x01\x00")
        # readelf -V layout: versions a library defines are not requirements.
        self.stub("readelf", '''#!/bin/sh
cat <<'OUT'
Version definition section '.gnu.version_d' contains 1 entry:
  0x001c: Rev: 1  Flags: none  Index: 2  Cnt: 1  Name: GLIBC_2.99
Version needs section '.gnu.version_r' contains 1 entry:
  000000: Version: 1  File: libc.so.6  Cnt: 1
OUT
printf '  0x0010:   Name: %s  Flags: none  Version: 2\\n' "$NEEDS"
''')

        def check(needs, floor):
            return subprocess.run(
                ["sh", "-ec", '. "$1"; check_glibc_floor "$2" "$3"', "sh",
                 str(SCRIPTS / "lib.sh"), str(tree), floor],
                env=dict(self.env, NEEDS=needs), capture_output=True, text=True)

        for needs, floor, expected in (
                ("GLIBC_2.39", "2.39", 0), ("GLIBC_2.43", "2.39", 1), ("GLIBC_2.4", "2.39", 0),
                ("GLIBC_2.43", "2.43", 0), ("GLIBC_ABI_DT_RELR", "2.39", 0),
                ("GLIBC_ABI_GNU2_TLS", "2.39", 1), ("GLIBCXX_3.4.33", "2.39", 0),
                ("GLIBCXX_3.4.35", "2.39", 1), ("CXXABI_1.3.17", "2.39", 1)):
            with self.subTest(needs=needs, floor=floor):
                result = check(needs, floor)
                self.assertEqual(result.returncode, expected, result.stderr)
                if expected:
                    self.assertIn(needs, result.stderr)
        self.assertIn("unknown glibc floor", check("GLIBC_2.4", "2.38").stderr)
        # Only ELF magic is inspected, so text that merely contains "ELF" passes.
        (tree / "binary").write_text("SELF-contained notes\n")
        self.assertEqual(check("GLIBC_2.43", "2.39").returncode, 0)

    def test_postgres_addon_compatibility_bounds(self):
        ts_2320 = '''# Common settings for our CI jobs
PG16_EARLIEST = "16.6"
PG16_LATEST = "16.15"
PG16_LATEST_WIN = "16.15"
PG17_EARLIEST = "17.3"
PG17_LATEST = "17.11"
PG18_EARLIEST = "18.0"
PG18_LATEST = "18.6"
PG18_LATEST_WIN = "18.6"
PG19_EARLIEST = "19rc1"
PG19_LATEST = "19rc1"
PG_LATEST = [PG16_LATEST, PG17_LATEST, PG18_LATEST]
'''
        ts_2321 = ts_2320.replace('PG16_LATEST = "16.15"', 'PG16_LATEST = "16.16"') \
                         .replace('PG18_LATEST = "18.6"', 'PG18_LATEST = "18.7"')
        # PG19_LATEST is stable but omitted from PG_LATEST: not supported yet.
        ts_unsupported_pg19 = ts_2321.replace('PG19_LATEST = "19rc1"', 'PG19_LATEST = "19.0"')
        cases = [
            (ts_2320, "16.6 18.6\n"),
            (ts_2321, "16.6 18.7\n"),
            (ts_unsupported_pg19, "16.6 18.7\n"),
            ('PG18_EARLIEST = "18.0"\nPG18_LATEST = "18.6"\n', "18.0 18.6\n"),
        ]
        for fixture, expected in cases:
            with self.subTest(expected=expected):
                result = self.run_lib("timescaledb_pg_bounds", fixture)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, expected)

        result = self.run_lib("pgvector_pg_bounds",
                              "Compile and install the extension (supports Postgres 15+)\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "15.0 -\n")

        assets = []
        for major in (15, 16, 17, 18, 19):
            for arch in ("x86_64", "aarch64"):
                assets.append(f"postgresql-{major}-vchord_1.5.0_{arch}-linux-gnu.zip")
                assets.append(f"postgresql-{major}-vchord_1.5.0_{arch}-linux-gnu.zip.sha256")
        assets.append("postgresql-17-vchord_1.5.0-1_amd64.deb")
        result = self.run_lib("vchord_pg_bounds", "\n".join(assets) + "\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "15 19\n")
        result = self.run_lib(
            "vchord_pg_bounds",
            "\n".join(a for a in assets if "_aarch64-linux-gnu.zip" not in a or "-19-" not in a) + "\n")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout, "15 18\n")
        result = self.run_lib("vchord_pg_bounds", "postgresql-18-vchord_1.5.0_x86_64-linux-gnu.zip\n")
        self.assertNotEqual(result.returncode, 0)

        for version, key, max_key in (("18.7", "180007", "180007"),
                                      ("18", "180000", "189999"),
                                      ("19.0", "190000", "190000")):
            with self.subTest(version=version):
                result = self.run_lib(f"pg_version_key {version}")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), key)
                result = self.run_lib(f"pg_version_max_key {version}")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout.strip(), max_key)

    def link_tools(self, *names):
        tools = self.root / "tools"
        tools.mkdir()
        for name in names:
            path = shutil.which(name)
            if path is not None:
                (tools / name).symlink_to(path)
        return tools

    def test_install_gcc16_uses_parallel_deb_cache(self):
        digest = hashlib.md5(b"test").hexdigest()
        self.stub("sudo", '#!/bin/sh\nexec "$@"\n')
        self.stub("chown", '#!/bin/sh\nexit 0\n')
        self.stub("id", '''#!/bin/sh
case "$1" in
-u) echo 1000 ;;
-g) echo 1000 ;;
esac
''')
        self.stub("timeout", '''#!/bin/sh
[ "$1" = -k ] && shift 2
shift
exec "$@"
''')
        self.stub("curl", '''#!/bin/sh
out=
while [ $# -gt 0 ]; do
    case "$1" in
    -o) out=$2; shift 2 ;;
    -*) shift ;;
    *) shift ;;
    esac
done
printf test >"$out"
''')
        self.stub("apt-get", f'''#!/bin/sh
for arg in "$@"; do
    if [ "$arg" = --print-uris ]; then
        printf "'mirror+file:/etc/apt/apt-mirrors.txt/pool/gcc-16.deb' gcc-16.deb 4 MD5Sum:{digest}\\n"
        printf "'mirror+file:/etc/apt/apt-mirrors.txt/pool/g++-16.deb' g++-16.deb 4 MD5Sum:{digest}\\n"
        exit 0
    fi
done
for tool in gcc-16 g++-16; do
    printf '#!/bin/sh\\nexit 0\\n' >"$TEST_ROOT/bin/$tool"
    chmod +x "$TEST_ROOT/bin/$tool"
done
''')
        mirror_list = self.root / "apt-mirrors.txt"
        mirror_list.write_text("https://example.invalid/ubuntu/\n")
        tools = self.link_tools("awk", "chmod", "cp", "cut", "find", "grep",
                                "md5", "md5sum", "mkdir", "mv", "rm", "sh", "tr",
                                "wc", "xargs", "sha256sum", "shasum")
        cache = self.root / "gcc16-cache"
        result = subprocess.run(
            ["/bin/sh", "-ec", '. "$1"; install_gcc16',
             "sh", str(SCRIPTS / "lib.sh")],
            env=dict(self.env, PATH=f"{self.bin}:{tools}",
                     GCC16_CACHE_DIR=str(cache),
                     GCC16_MIRROR_LIST=str(mirror_list)),
            capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((cache / "gcc-16.deb").read_text(), "test")
        self.assertEqual((cache / "g++-16.deb").read_text(), "test")
        self.assertTrue((self.bin / "gcc-16").exists())
        self.assertTrue((self.bin / "g++-16").exists())


if __name__ == "__main__":
    unittest.main()
