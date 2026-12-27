#!/bin/sh
# Run on Apple Silicon after downloading trusted release assets on a separate schedule.
set -eu
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$script_dir/lib.sh"
require_native_platform verify-darwin-release.sh darwin-arm64
product=${1:?product}
version=${2:?version}
asset=${3:?path to trusted tar.zst}
case "$product" in aws-lc | zlib-ng | zstd | sqlite) ;; *) exit 1 ;; esac
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
tar --zstd -xf "$asset" -C "$work"
root="$work/opt/$product"
for field in "product=$product" "version=$version" platform=darwin-arm64; do
	grep -Fx "$field" "$root/BUILD-INFO.txt"
done
# Previously published native zlib-ng archives predate CPU metadata.
if grep -Eq '^(cpu-baseline|open-sdk)=' "$root/BUILD-INFO.txt"; then
	grep -Fx cpu-baseline=apple-m1 "$root/BUILD-INFO.txt"
fi
verify_macho() {
	[ "$(lipo -archs "$1")" = arm64 ]
	codesign --verify --strict "$1"
}
for lib in "$root"/lib/*.dylib; do
	verify_macho "$lib"
done
case "$product" in
aws-lc) verify_macho "$root/bin/bssl"; verify_macho "$root/bin/openssl" ;;
sqlite) verify_macho "$root/bin/sqlite3" ;;
zstd) verify_macho "$root/bin/zstd" ;;
esac
case "$product" in
sqlite) [ "$(lipo -archs "$root/lib/libsqlite3.a")" = arm64 ] ;;
zstd) [ "$(lipo -archs "$root/lib/libzstd.a")" = arm64 ] ;;
esac
sh "$script_dir/library-smoke.sh" "$product" "$version" "$root" audit
