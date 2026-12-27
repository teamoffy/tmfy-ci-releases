#!/bin/sh
# Link a consumer against staged or unpacked headers and libraries. Only
# native hosts execute it. The scheduled Mac job uses the system linker.
set -eu
product=${1:?product}
version=${2:?version}
root=${3:?library prefix}
os=${4:?linux, macos, cross, or audit}
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

case "$product" in
aws-lc) libs="-lssl -lcrypto" ;;
sqlite) libs=-lsqlite3 ;;
zlib-ng) libs=-lz-ng ;;
zstd) libs=-lzstd ;;
*) exit 1 ;;
esac
case "$os" in
cross)
	set -- "--target=$DARWIN_TARGET" -isysroot "$DARWIN_SYSROOT" -mcpu=apple-m1 \
		-fuse-ld=mold -mlinker-version=705 ;;
linux | macos) set -- -fuse-ld=mold ;;
audit) [ "$(uname -s)-$(uname -m)" = Darwin-arm64 ]; set -- ;;
*) exit 1 ;;
esac
case "$os:$product" in
cross:sqlite | cross:zstd | audit:sqlite | audit:zstd)
	# Link the archive explicitly so the driver cannot prefer a dylib.
	"${CC:-cc}" -O3 -I"$root/include" "$script_dir/$product-smoke.c" \
		"$@" "$root/lib/lib${libs#-l}.a" -lz -o "$tmp/static"
	if [ "$os" = audit ]; then [ "$("$tmp/static")" = "$version" ]; fi ;;
esac
if [ "$os" = cross ]; then set -- "$@" -Wl,-v; fi
# shellcheck disable=SC2086 # fixed library flags above
if ! "${CC:-cc}" -O3 -I"$root/include" "$script_dir/$product-smoke.c" \
	-L"$root/lib" "$@" $libs -o "$tmp/smoke" >"$tmp/link.log" 2>&1; then
	cat "$tmp/link.log" >&2
	exit 1
fi
if [ "$os" = cross ]; then
	grep -Fx "$("$MOLD_LINKER" --version)" "$tmp/link.log"
	python3 "$script_dir/check-darwin-library.py" "$root" "$tmp/smoke"
	exit 0
fi

# Override /opt install names only for the process under test.
run_local() {
	LD_LIBRARY_PATH="$root/lib" DYLD_LIBRARY_PATH="$root/lib" "$@"
}
result=$(run_local "$tmp/smoke")
echo "smoke: $product $result"
case "$product" in
aws-lc) echo "$result" | grep -qi aws-lc ;;
sqlite)
	[ "$result" = "$version" ]
	[ "$(run_local "$root/bin/sqlite3" :memory: 'SELECT sqlite_version()')" = "$version" ] ;;
*) [ "$result" = "$version" ] ;;
esac
