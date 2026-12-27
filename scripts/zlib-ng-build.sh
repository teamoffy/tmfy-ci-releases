#!/bin/sh
# Build zlib-ng shared libs, smoke-test, and pack a tar.zst rooted at
# opt/zlib-ng (extract at / to install).
# usage: zlib-ng-build.sh <version>
# env:
#   ZLIB_NG_PLATFORM        asset platform suffix, e.g. linux-x64 (required)
#   ZLIB_NG_WORK            work dir (default .zlib-ng-work)
#   ZLIB_NG_UPSTREAM_SHA256 optional expected sha256 of the upstream source tarball
set -eu
version="${1:?usage: zlib-ng-build.sh <version>}"
platform="${ZLIB_NG_PLATFORM:?ZLIB_NG_PLATFORM must be set (e.g. linux-x64)}"
work="${ZLIB_NG_WORK:-$PWD/.zlib-ng-work}"
out="$work/out"
prefix="$work/stage/opt/zlib-ng"

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$script_dir/lib.sh"
os=$(library_build_os zlib-ng-build.sh "$platform")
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

url="https://github.com/zlib-ng/zlib-ng/archive/refs/tags/${version}.tar.gz"
tarball="$work/zlib-ng-${version}.tar.gz"
fetch "$url" "$tarball" "${ZLIB_NG_UPSTREAM_SHA256:-}"
upstream_sha=$(sha256_of "$tarball")
printf '%s\n' "$upstream_sha" >"$out/upstream-sha256.txt"
tar -xzf "$tarball" -C "$work"
src="$work/zlib-ng-${version}"

# Release build, shared libs; pin macOS dylib install names to /opt/zlib-ng/lib.
case "$os" in
macos | cross)
	extra_cmake="-DCMAKE_INSTALL_NAME_DIR=/opt/zlib-ng/lib"
	;;
*)
	extra_cmake=""
	;;
esac
# shellcheck disable=SC2086
cmake -S "$src" -B "$work/build" -G Ninja \
	-DCMAKE_BUILD_TYPE=Release \
	-DCMAKE_INSTALL_PREFIX=/opt/zlib-ng \
	-DCMAKE_INSTALL_LIBDIR=lib \
	-DBUILD_SHARED_LIBS=ON \
	-DZLIB_COMPAT=OFF \
	-DWITH_NATIVE_INSTRUCTIONS=OFF \
	-DWITH_RUNTIME_CPU_DETECTION=ON \
	$extra_cmake
cmake --build "$work/build" --parallel "$(ncpu)"
DESTDIR="$work/stage" cmake --install "$work/build"

sh "$script_dir/library-smoke.sh" zlib-ng "$version" "$prefix" "$os"

{
	echo "product=zlib-ng"
	echo "version=$version"
	echo "platform=$platform"
	echo "install-prefix=/opt/zlib-ng"
	echo "cpu-baseline=$CPU_BASELINE"
	echo "linker=$("$MOLD_LINKER" --version)"
	if [ "$os" = cross ]; then darwin_cross_info; fi
	echo "cflags=$CFLAGS"
	echo "cxxflags=$CXXFLAGS"
	echo "upstream-url=$url"
	echo "upstream-sha256=$upstream_sha"
	echo "flags=Release BUILD_SHARED_LIBS=ON ZLIB_COMPAT=OFF WITH_NATIVE_INSTRUCTIONS=OFF WITH_RUNTIME_CPU_DETECTION=ON"
	echo "cc=$(${CC:-cc} --version | head -n 1)"
	echo "cmake=$(cmake --version | head -n 1)"
	true
} >"$prefix/BUILD-INFO.txt"

python3 "$script_dir/check-package-metadata.py" "$prefix" "$work"

asset="$out/zlib-ng-${version}-${platform}.tar.zst"
sh "$script_dir/pack.sh" "$work/stage" "$asset" opt

# Re-extract the archive and re-check layout, links, and (macOS) signatures.
verify="$work/verify"
verify_extract "$asset" "$verify"
[ -f "$verify/opt/zlib-ng/BUILD-INFO.txt" ] || {
	echo "zlib-ng-build.sh: packaged archive is missing BUILD-INFO.txt" >&2
	exit 1
}
if [ "$os" = cross ]; then
	sh "$script_dir/library-smoke.sh" zlib-ng "$version" "$verify/opt/zlib-ng" "$os"
elif [ "$os" = macos ]; then
	[ -e "$verify/opt/zlib-ng/lib/libz-ng.dylib" ] || {
		echo "zlib-ng-build.sh: packaged archive is missing libz-ng" >&2
		exit 1
	}
	for lib in "$verify"/opt/zlib-ng/lib/*.dylib; do
		codesign --verify "$lib"
	done
else
	[ -e "$verify/opt/zlib-ng/lib/libz-ng.so" ] || {
		echo "zlib-ng-build.sh: packaged archive is missing libz-ng" >&2
		exit 1
	}
fi
echo "built $asset"
