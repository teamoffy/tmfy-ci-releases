#!/bin/sh
# Build zstd shared/static libs, smoke-test, and pack a tar.zst rooted at
# opt/zstd (extract at / to install).
# usage: zstd-build.sh <version>
# env:
#   ZSTD_PLATFORM        asset platform suffix, e.g. linux-x64 (required)
#   ZSTD_WORK            work dir (default .zstd-work)
#   ZSTD_UPSTREAM_SHA256 optional expected sha256 of the upstream source tarball
set -eu
version="${1:?usage: zstd-build.sh <version>}"
platform="${ZSTD_PLATFORM:?ZSTD_PLATFORM must be set (e.g. linux-x64)}"
work="${ZSTD_WORK:-$PWD/.zstd-work}"
out="$work/out"
prefix="$work/stage/opt/zstd"

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$script_dir/lib.sh"
os=$(library_build_os zstd-build.sh "$platform")
setup_cpu_baseline "$platform"
rm -rf "$work"
mkdir -p "$prefix" "$out"

# ------------------------------------------------------------------ toolchain
if [ "$os" = cross ]; then
	setup_darwin_cross "$work" "$script_dir"
elif [ "$os" = linux ]; then
	apt_update
	sudo apt-get install -y --no-install-recommends \
		build-essential cmake ninja-build python3 zstd
	setup_linux_toolchain
else
	for f in cmake ninja zstd; do
		command -v "$f" >/dev/null 2>&1 || brew install "$f"
	done
	setup_macos_toolchain
fi

url="https://github.com/facebook/zstd/archive/refs/tags/v${version}.tar.gz"
tarball="$work/zstd-${version}.tar.gz"
fetch "$url" "$tarball" "${ZSTD_UPSTREAM_SHA256:-}"
upstream_sha=$(sha256_of "$tarball")
printf '%s\n' "$upstream_sha" >"$out/upstream-sha256.txt"
tar -xzf "$tarball" -C "$work"
src="$work/zstd-${version}/build/cmake"

case "$os" in
macos | cross) extra_cmake="-DCMAKE_INSTALL_NAME_DIR=/opt/zstd/lib" ;;
*) extra_cmake="" ;;
esac
# shellcheck disable=SC2086
cmake -S "$src" -B "$work/build" -G Ninja \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_INSTALL_PREFIX=/opt/zstd \
	-DCMAKE_INSTALL_LIBDIR=lib \
	-DZSTD_BUILD_SHARED=ON \
	-DZSTD_BUILD_STATIC=ON \
	-DZSTD_BUILD_PROGRAMS=ON \
	$extra_cmake
cmake --build "$work/build" --parallel "$(ncpu)"
DESTDIR="$work/stage" cmake --install "$work/build"

sh "$script_dir/library-smoke.sh" zstd "$version" "$prefix" "$os"

{
	echo "product=zstd"
	echo "version=$version"
	echo "platform=$platform"
	echo "install-prefix=/opt/zstd"
	echo "cpu-baseline=$CPU_BASELINE"
	echo "linker=$("$MOLD_LINKER" --version)"
	if [ "$os" = cross ]; then darwin_cross_info; fi
	echo "cflags=$CFLAGS"
	echo "cxxflags=$CXXFLAGS"
	echo "upstream-url=$url"
	echo "upstream-sha256=$upstream_sha"
	echo "flags=Release ZSTD_BUILD_SHARED=ON ZSTD_BUILD_STATIC=ON ZSTD_BUILD_PROGRAMS=ON"
	echo "cc=$(${CC:-cc} --version | head -n 1)"
	echo "cmake=$(cmake --version | head -n 1)"
	true
} >"$prefix/BUILD-INFO.txt"

python3 "$script_dir/check-package-metadata.py" "$prefix" "$work"

asset="$out/zstd-${version}-${platform}.tar.zst"
sh "$script_dir/pack.sh" "$work/stage" "$asset" opt

# Re-extract the archive and re-check layout, links, and (macOS) signatures.
verify="$work/verify"
verify_extract "$asset" "$verify"
[ -f "$verify/opt/zstd/BUILD-INFO.txt" ] && [ -f "$verify/opt/zstd/include/zstd.h" ] || {
	echo "zstd-build.sh: packaged archive layout unexpected" >&2
	exit 1
}
if [ "$os" = cross ]; then
	sh "$script_dir/library-smoke.sh" zstd "$version" "$verify/opt/zstd" "$os"
elif [ "$os" = macos ]; then
	for lib in "$verify"/opt/zstd/lib/*.dylib; do
		codesign --verify "$lib"
	done
else
	[ -e "$verify/opt/zstd/lib/libzstd.so" ] || {
		echo "zstd-build.sh: packaged archive is missing libzstd.so" >&2
		exit 1
	}
fi
echo "built $asset"
