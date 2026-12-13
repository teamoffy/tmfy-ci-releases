#!/bin/sh
# Mirror PhotoStructure's sqlite-vec loadable extension as tar.zst assets rooted
# at opt/sqlite-vec (extract at / to install into /opt/sqlite-vec).
# usage: sqlite-vec-repack.sh <version>
# env:
#   SQLITE_VEC_WORK       work dir (default .sqlite-vec-work)
#   SQLITE_VEC_PLATFORMS  space-separated subset to build (default: all three)
set -eu
version="${1:?usage: sqlite-vec-repack.sh <version>}"
work="${SQLITE_VEC_WORK:-$PWD/.sqlite-vec-work}"
out="$work/out"
platforms="${SQLITE_VEC_PLATFORMS:-linux-x64 linux-arm64 darwin-arm64}"

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$script_dir/lib.sh"
rm -rf "$work"
mkdir -p "$out" "$work/dl"

ensure_cmds zstd python3 # preinstalled on the runner images

# The fork publishes only npm packages; the versioned tarball carries the
# per-platform vec0 binaries under package/dist/<platform>/.
registry="https://registry.npmjs.org/@photostructure%2Fsqlite-vec"
meta="$work/dl/npm-metadata.json"
fetch "$registry/$version" "$meta"
tarball=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["dist"]["tarball"])' "$meta")
integrity=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["dist"]["integrity"])' "$meta")
[ -n "$tarball" ] && [ -n "$integrity" ] || {
	echo "sqlite-vec-repack.sh: npm metadata for $version is missing dist.tarball/dist.integrity" >&2
	exit 1
}

tgz="$work/dl/sqlite-vec-$version.tgz"
fetch "$tarball" "$tgz"
actual=$(sha256_of "$tgz")

# npm publishes dist.integrity as an SRI digest; verify it before trusting the
# payload, then keep the SHA-256 in BUILD-INFO.txt for review.
sri="sha512-$(python3 - "$tgz" <<'PYEOF'
import base64
import hashlib
import sys

with open(sys.argv[1], "rb") as archive:
    print(base64.b64encode(hashlib.sha512(archive.read()).digest()).decode())
PYEOF
)"
if [ "$sri" != "$integrity" ]; then
	echo "sqlite-vec-repack.sh: SRI mismatch for $tarball: expected $integrity, got $sri" >&2
	exit 1
fi

rm -rf "$work/dl/npm"
mkdir -p "$work/dl/npm"
tar -xzf "$tgz" -C "$work/dl/npm"
pkg="$work/dl/npm/package"
python3 - "$pkg/package.json" "$version" <<'PYEOF'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as manifest:
    package = json.load(manifest)
expected = {"name": "@photostructure/sqlite-vec", "version": sys.argv[2]}
for key, value in expected.items():
    if package.get(key) != value:
        sys.exit(
            f"sqlite-vec-repack.sh: package {key}={package.get(key)!r}, expected {value!r}"
        )
PYEOF

# Smoke loads vec0 and checks vec_version(); only meaningful when the host can
# execute the platform's binary.
cat >"$work/smoke.py" <<'PYEOF'
import os
import sqlite3
import sys

con = sqlite3.connect(":memory:")
con.enable_load_extension(True)
con.load_extension(os.environ["VEC0"])
got = con.execute("select vec_version()").fetchone()[0]
print(f"smoke: vec_version()={got}")
sys.exit(0 if got == os.environ["VEC0_VERSION"] else 3)
PYEOF

host="$(uname -s)-$(uname -m)"
for platform in $platforms; do
	case "$platform" in
	linux-x64 | linux-arm64) ext=so ;;
	darwin-arm64) ext=dylib ;;
	*)
		echo "sqlite-vec-repack.sh: unsupported platform '$platform'" >&2
		exit 1
		;;
	esac
	payload="$pkg/dist/$platform/vec0.$ext"
	[ -f "$payload" ] || {
		echo "sqlite-vec-repack.sh: npm tarball does not contain dist/$platform/vec0.$ext" >&2
		exit 1
	}

	rm -rf "$work/stage"
	prefix="$work/stage/opt/sqlite-vec"
	mkdir -p "$prefix/lib"
	cp "$payload" "$prefix/lib/vec0.$ext"

	{
		echo "product=sqlite-vec"
		echo "version=$version"
		echo "platform=$platform"
		echo "source=npm"
		echo "upstream-url=$tarball"
		echo "upstream-sha256=$actual"
		echo "upstream-integrity=$integrity"
		echo "recipe=repack of the @photostructure/sqlite-vec npm loadable vec0 extension (SRI verified)"
	} >"$prefix/BUILD-INFO.txt"

	asset="$out/sqlite-vec-${version}-${platform}.tar.zst"
	sh "$script_dir/pack.sh" "$work/stage" "$asset" opt

	# Re-extract and confirm the repack preserved the payload, then load the
	# extension natively when the host matches the target.
	verify="$work/verify"
	verify_extract "$asset" "$verify"
	vec0="$verify/opt/sqlite-vec/lib/vec0.$ext"
	[ -s "$vec0" ] || {
		echo "sqlite-vec-repack.sh: packaged archive is missing opt/sqlite-vec/lib/vec0.$ext" >&2
		exit 1
	}
	case "$platform-$host" in
	linux-x64-Linux-x86_64 | linux-arm64-Linux-aarch64 | darwin-arm64-Darwin-arm64)
		VEC0="$vec0" VEC0_VERSION="v$version" python3 "$work/smoke.py" || {
			echo "sqlite-vec-repack.sh: vec_version() mismatch for $platform" >&2
			exit 1
		}
		;;
	*) echo "smoke: skipped load test (host $host cannot run $platform)" ;;
	esac
	echo "mirrored $asset"
done
