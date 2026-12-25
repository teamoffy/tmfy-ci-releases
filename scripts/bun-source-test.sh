#!/bin/sh
# Offline Bun source configuration and build-gate tests.
set -eu
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/bun-source-config.sh
. "$script_dir/bun-source-config.sh"
bun_source_config 1.5.0 '' ''
[ "$bun_ref" = bun-v1.5.0 ]
[ "$bun_canary" = off ]
[ "$bun_remove" = aot,lint,fmt ]
[ "$bun_release_tag" = bun/v1.5.0 ]
[ "$bun_asset_version" = 1.5.0 ]
bun_source_config 1.5.0 '' bundler,aot,bundler
[ "$bun_remove" = aot,bundler ]
[ "$bun_release_tag" = bun-custom/v1.5.0-aot-bundler-r3 ]
[ "$bun_asset_version" = v1.5.0-aot-bundler-r3 ]
bun_source_config 1.5.0 9749a871ac9f4fec0bc51eea60116890314e5e37 ''
[ "$bun_release_tag" = bun-custom/dev-9749a871ac9f4fec0bc51eea60116890314e5e37-aot-lint-fmt-r3 ]
bun_source_config 1.5.0 9749a871ac9f4fec0bc51eea60116890314e5e37 none
[ "$bun_canary" = on ]
[ "$bun_release_tag" = bun-custom/dev-9749a871ac9f4fec0bc51eea60116890314e5e37-none-r3 ]
for bad in sqlite pm cli fetch unknown aot,,fmt "aot,"; do
	if bun_source_config 1.5.0 '' "$bad" >/dev/null 2>&1; then
		echo "Accepted forbidden removal: $bad" >&2; exit 1
	fi
done
for bad in canary master HEAD 9749a87; do
	if bun_source_config 1.5.0 "$bad" aot >/dev/null 2>&1; then
		echo "Accepted unpinned development ref: $bad" >&2; exit 1
	fi
done
for bad in '1.5.0;exit' 1 1.5 1..5 1.5.0.0 01.5.0 .1.5.0 1.5.; do
	if bun_source_config "$bad" '' aot >/dev/null 2>&1; then
		echo "Accepted invalid version: $bad" >&2; exit 1
	fi
done
echo 'Bun source configuration tests passed'
tmp=$(mktemp -d "${TMPDIR:-/tmp}/bun-source-test.XXXXXX")
trap 'rm -rf "$tmp"' EXIT INT TERM
for channel in nightly-2026-11-14 nightly-2026-12-15; do
	printf '[toolchain]\nchannel = "%s" # source pin\n' "$channel" >"$tmp/rust-toolchain.toml"
	[ "$(bun_source_rust_channel "$tmp/rust-toolchain.toml")" = "$channel" ]
done
printf '[toolchain]\nchannel = "nightly"\n' >"$tmp/rust-toolchain.toml"
if bun_source_rust_channel "$tmp/rust-toolchain.toml"; then
	echo 'Bootstrap accepted a moving Rust channel' >&2; exit 1
fi

# Mock only transport: prove stable default asks for a release tag and rejects
# source without trimmable support BEFORE build/bootstrap/pack can execute.
mkdir -p "$tmp/bin"
cat >"$tmp/bin/git" <<'MOCK'
#!/bin/sh
set -eu
if [ "$1" = init ]; then
	mkdir -p "$3/scripts/build"
	printf 'no optional-feature support\n' >"$3/scripts/build/config.ts"
	exit
fi
[ "$1" = -C ] || exit 2
shift 2
while [ "$1" = -c ]; do shift 2; done
case "$1" in
remote | checkout) ;;
diff) printf '%s\n' "${MOCK_DIFF:-prepared-diff}" ;;
fetch) printf '%s\n' "$*" >>"$MOCK_LOG" ;;
rev-parse) printf '%s\n' 1111111111111111111111111111111111111111 ;;
*) echo "Unexpected git command: $*" >&2; exit 2 ;;
esac
MOCK
chmod +x "$tmp/bin/git"
if PATH="$tmp/bin:$PATH" MOCK_LOG="$tmp/fetch.log" BUN_WORK="$tmp/work" \
	BUN_DEVELOPMENT_COMMIT='' BUN_REMOVE=aot \
	sh "$script_dir/bun-source-build.sh" 1.5.0 prepare >"$tmp/result" 2>&1; then
	echo 'Unsupported stable source was accepted' >&2; exit 1
fi
grep -qx 'fetch --depth=1 origin bun-v1.5.0' "$tmp/fetch.log"
grep -q 'does not support trimmable builds' "$tmp/result"
echo 'Stable fail-closed source tests passed'

# A fake compiler verifies commit precedence and canary selection without doing
# a native build. Exit 42 deliberately stops before any packaging is attempted.
# shellcheck source=/dev/null
. "$script_dir/lib.sh"
cat >"$tmp/bin/fake-build" <<'MOCK'
#!/bin/sh
set -eu
printf 'GIT_SHA=%s\nGITHUB_SHA=%s\nBUILDKITE_COMMIT=%s\n' \
	"${GIT_SHA:-missing}" "${GITHUB_SHA:-missing}" "${BUILDKITE_COMMIT:-missing}" >"$MOCK_BUILD_LOG"
printf 'BUN_CUSTOM_LINK_JOBS=%s\n' "${BUN_CUSTOM_LINK_JOBS:-missing}" >>"$MOCK_BUILD_LOG"
printf '%s\n' "$@" >>"$MOCK_BUILD_LOG"
exit 42
MOCK
chmod +x "$tmp/bin/fake-build"
for channel in stable development; do
	commit=1111111111111111111111111111111111111111
	dev=
	ref=bun-v1.5.0
	canary=off
	if [ "$channel" = development ]; then dev=$commit; ref=$commit; canary=on; fi
	printf '%s\n' "$ref" >"$tmp/work/source-ref"
	printf '%s\n' "$commit" >"$tmp/work/source-commit"
	sha256_of "$script_dir/patches/bun-runtime-cli.patch" >"$tmp/work/patch-sha256"
	printf 'prepared-diff\n' >"$tmp/work/prepared-source.diff"
	rc=0
	PATH="$tmp/bin:$PATH" MOCK_BUILD_LOG="$tmp/build.log" \
		GITHUB_SHA=recipe-sha BUILDKITE_COMMIT=other-recipe-sha BUN_CUSTOM_LINK_JOBS=3 \
		BUN_WORK="$tmp/work" BUN_DEVELOPMENT_COMMIT="$dev" BUN_REMOVE=aot \
		BUN_BOOTSTRAP_BUN="$tmp/bin/fake-build" \
		sh "$script_dir/bun-source-build.sh" 1.5.0 build >"$tmp/build-result" 2>&1 || rc=$?
	[ "$rc" -eq 42 ] || { cat "$tmp/build-result" >&2; exit 1; }
	grep -qx "GIT_SHA=$commit" "$tmp/build.log"
	grep -qx 'GITHUB_SHA=missing' "$tmp/build.log"
	grep -qx 'BUILDKITE_COMMIT=missing' "$tmp/build.log"
	grep -qx -- "--canary=$canary" "$tmp/build.log"
	grep -qx 'BUN_CUSTOM_LINK_JOBS=3' "$tmp/build.log"
done
echo 'Source commit precedence and canary selection tests passed'

rc=0
PATH="$tmp/bin:$PATH" MOCK_DIFF=unexpected-source-edit BUN_WORK="$tmp/work" \
	BUN_DEVELOPMENT_COMMIT="$commit" BUN_REMOVE=aot \
	BUN_BOOTSTRAP_BUN="$tmp/bin/fake-build" \
	sh "$script_dir/bun-source-build.sh" 1.5.0 build >"$tmp/modified-result" 2>&1 || rc=$?
[ "$rc" -eq 1 ]
grep -q 'Tracked Bun source changed after prepare' "$tmp/modified-result"
echo 'Tracked source mutation rejection test passed'
# Real Git verifies that tracked edits/removing the patch are rejected, while
# untracked build artifacts do not alter the recorded source diff.
real_work="$tmp/real-work"
mkdir -p "$real_work/source"
git -C "$real_work/source" init -q
printf 'before\n' >"$real_work/source/feature.txt"
git -C "$real_work/source" add feature.txt
git -C "$real_work/source" -c user.name=Test -c user.email=test@example.invalid commit -qm baseline
real_commit=$(git -C "$real_work/source" rev-parse HEAD)
printf 'patched\n' >"$real_work/source/feature.txt"
git -C "$real_work/source" diff --binary --no-ext-diff HEAD >"$real_work/prepared-source.diff"
printf '%s\n' "$real_commit" >"$real_work/source-ref"
printf '%s\n' "$real_commit" >"$real_work/source-commit"
sha256_of "$script_dir/patches/bun-runtime-cli.patch" >"$real_work/patch-sha256"
mkdir -p "$real_work/source/build/release"
printf 'generated\n' >"$real_work/source/build/release/generated-output"
for change in untracked edited removed; do
	case "$change" in
		edited) printf 'edited after prepare\n' >"$real_work/source/feature.txt" ;;
		removed) git -C "$real_work/source" checkout -- feature.txt ;;
	esac
	rc=0
	MOCK_BUILD_LOG="$tmp/real-build.log" BUN_WORK="$real_work" \
		BUN_DEVELOPMENT_COMMIT="$real_commit" BUN_REMOVE=aot \
		BUN_BOOTSTRAP_BUN="$tmp/bin/fake-build" \
		sh "$script_dir/bun-source-build.sh" 1.5.0 build >"$tmp/real-result" 2>&1 || rc=$?
	if [ "$change" = untracked ]; then
		[ "$rc" -eq 42 ] || { cat "$tmp/real-result" >&2; exit 1; }
	else
		[ "$rc" -eq 1 ]
		grep -q 'Tracked Bun source changed after prepare' "$tmp/real-result"
	fi
done
echo 'Real Git source integrity and untracked-output tests passed'
# Platform mismatch is rejected before attempting any source/network operation.
rc=0
BUN_WORK="$tmp/mismatch" BUN_PLATFORM=not-a-native-platform \
	sh "$script_dir/bun-source-build.sh" 1.5.0 prepare >"$tmp/mismatch-result" 2>&1 || rc=$?
[ "$rc" -eq 1 ]
grep -q 'Native build required' "$tmp/mismatch-result"
# Mock uname only to inspect native Mac build arguments, never execute Mac code.
cat >"$tmp/bin/uname" <<'MOCK'
#!/bin/sh
case "$1" in -s) echo Darwin ;; -m) echo arm64 ;; *) exit 1 ;; esac
MOCK
chmod +x "$tmp/bin/uname"
printf 'prepared-diff\n' >"$tmp/work/prepared-source.diff"
rc=0
PATH="$tmp/bin:$PATH" MOCK_BUILD_LOG="$tmp/mac-build.log" BUN_WORK="$tmp/work" \
	BUN_PLATFORM=darwin-aarch64 BUN_DEVELOPMENT_COMMIT="$commit" BUN_REMOVE=aot \
	BUN_BOOTSTRAP_BUN="$tmp/bin/fake-build" \
	sh "$script_dir/bun-source-build.sh" 1.5.0 build >"$tmp/mac-result" 2>&1 || rc=$?
[ "$rc" -eq 42 ] || { cat "$tmp/mac-result" >&2; exit 1; }
grep -qx -- '--macos-lld=on' "$tmp/mac-build.log"
grep -qx -- '--osx-deployment-target=13.0' "$tmp/mac-build.log"
echo 'Native platform gate and macOS LLD argument tests passed'
# Exercise release gating with synthetic metadata, never native Mac binaries.
python3 - "$script_dir/bun-source-release-verify.py" "$tmp/release-gate" <<'PYTEST'
import json, pathlib, subprocess, sys
checker, root = sys.argv[1], pathlib.Path(sys.argv[2])
root.mkdir()
platforms = ("linux-x64", "linux-aarch64", "darwin-aarch64")
for platform in platforms:
    p = dict(recipe="r3", platform=platform, sourceCommit="a" * 40, buildRevision="a" * 40,
             sourcePatchSHA256="b" * 64, sourceReference="bun-v1.5.0", remove=["aot"],
             removalMetadataVerified=True, sourceRegressionPassed=True, nativeValidation="passed",
             nativeValidationPlatform=platform, nativeValidationRevision="a" * 40,
             nativeSignature="verified" if platform == "darwin-aarch64" else "unsigned")
    (root / f"bun-{platform}-provenance.json").write_text(json.dumps(p))
    (root / f"bun-v1.5.0-aot-r3-{platform}.tar.zst").touch()
def passes():
    return subprocess.run([sys.executable, checker, str(root)], capture_output=True).returncode == 0
assert passes(), "Complete native metadata should pass"
file = root / "bun-darwin-aarch64-provenance.json"
good = file.read_text()
p = json.loads(good)
p["nativeValidation"] = "pending"
file.write_text(json.dumps(p))
assert not passes(), "An unvalidated Mac candidate must fail"
p = json.loads(good)
p["nativeSignature"] = "unsigned"
file.write_text(json.dumps(p))
assert not passes(), "Unsigned ARM64 Mac must fail"
file.write_text(good)
(root / "bun-linux-aarch64-provenance.json").rename(root / "missing-platform.json")
assert not passes(), "A missing supported platform must fail"
(root / "missing-platform.json").rename(root / "bun-linux-aarch64-provenance.json")
p = json.loads(good)
p["sourceCommit"] = p["buildRevision"] = p["nativeValidationRevision"] = "c" * 40
file.write_text(json.dumps(p))
assert not passes(), "Mixed source commits must fail"
file.write_text(good)
(root / "unexpected.tar.zst").touch()
assert not passes(), "Unexpected archives must fail"
print("Three-platform native release gate tests passed")
PYTEST
