#!/bin/sh
set -eu
version="${1:?usage: sqlite-build.sh <version>}"
platform="${SQLITE_PLATFORM:?SQLITE_PLATFORM must be set}"
encoded=$(printf '%s\n' "$version" | awk -F. '
	NR == 1 && NF == 3 && $1 ~ /^3$/ && $2 ~ /^(0|[1-9][0-9]?)$/ && $3 ~ /^(0|[1-9][0-9]?)$/ {
		printf "%d%02d%02d00", $1, $2, $3; valid = 1
	}
	END { if (NR != 1 || !valid) exit 1 }
') || {
	echo "sqlite-build.sh: invalid SQLite version '$version' (expected 3.MINOR.PATCH)" >&2
	exit 1
}
work="${SQLITE_WORK:-$PWD/.sqlite-work}"
out="$work/out"
prefix="$work/stage/opt/sqlite"

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "$script_dir/lib.sh"
os=$(library_build_os sqlite-build.sh "$platform")
setup_cpu_baseline "$platform"
rm -rf "$work"
mkdir -p "$prefix" "$out"

if [ "$os" = cross ]; then
	setup_darwin_cross "$work" "$script_dir"
elif [ "$os" = linux ]; then
	apt_update
	sudo apt-get install -y --no-install-recommends build-essential python3 zstd
	setup_linux_toolchain
	LDFLAGS="$LDFLAGS -Wl,-rpath,/opt/sqlite/lib"
	export LDFLAGS
else
	ensure_cmds make python3 zstd
	setup_macos_toolchain
fi

release_log="https://www.sqlite.org/releaselog/$(printf '%s' "$version" | tr . _).html"
fetch "$release_log" "$work/release.html"
year=$(sed -n 's/.*SQLite Release [^ ]* On \([0-9][0-9][0-9][0-9]\)-.*/\1/p' "$work/release.html" | sort -u)
core_sha3=$(sed -n 's/.*SHA3-256 for sqlite3.c: *\([0-9a-f]\{64\}\).*/\1/p' "$work/release.html")
[ -n "$year" ] && [ -n "$core_sha3" ] || {
	echo "sqlite-build.sh: release date or sqlite3.c SHA3-256 missing from $release_log" >&2
	exit 1
}
url="https://www.sqlite.org/$year/sqlite-autoconf-$encoded.tar.gz"
tarball="$work/sqlite-$version.tar.gz"
fetch "$url" "$tarball" "${SQLITE_UPSTREAM_SHA256:-}"
upstream_sha=$(sha256_of "$tarball")
printf '%s\n' "$upstream_sha" >"$out/upstream-sha256.txt"
tar -xzf "$tarball" -C "$work"
src="$work/sqlite-autoconf-$encoded"
actual_sha3=$(python3 -c 'import hashlib, pathlib, sys; print(hashlib.sha3_256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())' "$src/sqlite3.c")
[ "$actual_sha3" = "$core_sha3" ] || {
	echo "sqlite-build.sh: sqlite3.c SHA3-256 mismatch: expected $core_sha3, got $actual_sha3" >&2
	exit 1
}

(
	cd "$src"
	set -- --prefix=/opt/sqlite --disable-readline --disable-static-shell \
		--fts5 --rtree --dbstat --column-metadata --scanstatus
	if [ "$os" = linux ]; then
		set -- "$@" --soname=legacy
	fi
	if [ "$os" = cross ]; then
		CC="clang --target=$DARWIN_TARGET -isysroot $DARWIN_SYSROOT" ./configure "$@" --host=aarch64-apple-darwin
	else
		./configure "$@"
	fi
	make -j"$(ncpu)"
	make DESTDIR="$work/stage" install
)

smoke() {
	[ -s "$1/lib/libsqlite3.a" ]
	[ -s "$1/include/sqlite3.h" ] && [ -s "$1/include/sqlite3ext.h" ]
	case "$os" in
	linux) [ -s "$1/lib/libsqlite3.so" ] ;;
	*) [ -s "$1/lib/libsqlite3.dylib" ] ;;
	esac
	sh "$script_dir/library-smoke.sh" sqlite "$version" "$1" "$os"
}
smoke "$prefix"

{
	echo "product=sqlite"
	echo "version=$version"
	echo "platform=$platform"
	echo "cpu-baseline=$CPU_BASELINE"
	echo "linker=$("$MOLD_LINKER" --version)"
	if [ "$os" = cross ]; then darwin_cross_info; fi
	echo "cflags=$CFLAGS"
	echo "cxxflags=$CXXFLAGS"
	echo "upstream-url=$url"
	echo "upstream-sha256=$upstream_sha"
	echo "sqlite3.c-sha3-256=$core_sha3"
	echo "flags=shared static dynamic-shell fts5 rtree dbstat column-metadata scanstatus threadsafe load-extension"
	${CC:-cc} --version
} >"$prefix/BUILD-INFO.txt"

python3 "$script_dir/check-package-metadata.py" "$prefix" "$work"
asset="$out/sqlite-$version-$platform.tar.zst"
sh "$script_dir/pack.sh" "$work/stage" "$asset" opt
verify_extract "$asset" "$work/verify"
smoke "$work/verify/opt/sqlite"
if [ "$os" = macos ]; then
	for library in "$work/verify/opt/sqlite/lib/"*.dylib; do
		codesign --verify "$library"
	done
fi
echo "built $asset"
