#!/bin/sh
# Native prerequisites for building Bun source (bootstrap Bun 1.4.4).
# Usage: BUN_WORK=/absolute/work sh scripts/bun-source-bootstrap.sh
# Then source "$BUN_WORK/toolchain.env" before invoking scripts/build.ts.
# No sudo, shell-profile edits, or system package installs. macOS requires
# Homebrew LLVM 23.1.x and a ready, existing Xcode SDK. No SDK downloads or
# license acceptance are performed here. Native lld support is patched separately.
set -eu
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$script_dir/lib.sh"
# shellcheck source=scripts/bun-source-config.sh
. "$script_dir/bun-source-config.sh"
fail() { printf 'bun-source-bootstrap: %s\n' "$*" >&2; exit 1; }
[ -n "${BUN_WORK:-}" ] || fail 'Set BUN_WORK to a dedicated work directory.'
native=$(native_platform)
case "$native" in
linux-arm64) native=linux-aarch64 ;;
darwin-arm64) native=darwin-aarch64 ;;
esac
[ "${BUN_PLATFORM:-$native}" = "$native" ] || fail "Native build required: $native cannot build $BUN_PLATFORM"
mkdir -p "$BUN_WORK"
BUN_WORK=$(CDPATH='' cd -- "$BUN_WORK" && pwd)
rust_channel=$(bun_source_rust_channel "$BUN_WORK/source/rust-toolchain.toml") ||
	fail 'Prepare Bun source in BUN_WORK with a dated nightly in rust-toolchain.toml.'
toolchain=$BUN_WORK/toolchain
cache=$toolchain/downloads
os=$(uname -s)
case $(uname -m) in x86_64) cpu=x86_64; arch=x64 ;; aarch64 | arm64) cpu=aarch64; arch=aarch64 ;; *) fail 'Only x86_64 and aarch64 hosts are supported.' ;; esac
case $os in Linux) platform=linux ;; Darwin) platform=darwin ;; *) fail 'Only Linux and macOS hosts are supported.' ;; esac
for cmd in curl tar unzip zip make pkg-config perl python3 git; do
	command -v "$cmd" >/dev/null 2>&1 || fail "Missing $cmd; install the host build prerequisite and retry."
done
if ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1; then fail 'Install sha256sum or shasum.'; fi
if [ "$os" = Linux ]; then
	for cmd in gcc g++ dpkg-deb xz zstd; do
		command -v "$cmd" >/dev/null 2>&1 || fail "Missing $cmd; install the host build prerequisite and retry."
	done
else
	command -v brew >/dev/null 2>&1 || fail 'macOS requires Homebrew with llvm@23 installed.'
	command -v xcrun >/dev/null 2>&1 || fail 'Install the Xcode command line tools.'
	macos_sdk=$(xcrun --sdk macosx --show-sdk-path) || fail 'Xcode SDK is not ready; select an installed Xcode and complete its setup yourself.'
	[ -d "$macos_sdk/usr/include" ] && [ -d "$macos_sdk/System/Library/Frameworks" ] || fail 'The selected Xcode macOS SDK is incomplete.'
	xcrun --sdk macosx --find clang >/dev/null || fail 'Xcode command line tools are not ready; complete Xcode setup yourself.'
fi
mkdir -p "$cache" "$toolchain" "$BUN_WORK/build-cache"
# Cache downloads only after hash verification; never trust partial downloads.
download() {
	dest=$cache/$2
	if [ -f "$dest" ]; then check_sha "$dest" "$3"; else
		fetch "$1" "$dest.partial" "$3"
		mv "$dest.partial" "$dest"
	fi
}
# NASM is needed by libjpeg-turbo on x64. Build locally when the host
# does not provide it. Digest computed from NASM's official release archive;
# the upstream directory does not publish a checksum sidecar.
if [ "$arch" = x64 ] && ! command -v nasm >/dev/null 2>&1; then
	if [ ! -x "$toolchain/nasm/bin/nasm" ]; then
		download 'https://www.nasm.us/pub/nasm/releasebuilds/2.16.03/nasm-2.16.03.tar.xz' \
			'nasm-2.16.03.tar.xz' 1412a1c760bbd05db026b6c0d1657affd6631cd0a63cddb6f73cc6d4aa616148
		mkdir -p "$toolchain/nasm-source"
		tar -xJf "$cache/nasm-2.16.03.tar.xz" --strip-components=1 -C "$toolchain/nasm-source"
		(cd "$toolchain/nasm-source" && ./configure --prefix="$toolchain/nasm" && make -j2 && make install)
	fi
	"$toolchain/nasm/bin/nasm" --version
fi
case $platform-$arch in
	linux-x64)
		bun_sha=bf8ccbfb2b0b80159e0f9a6d15c55317add8077534dbc6130a3edb52fccb395c
		rust_sha=dd881cd289f588cae10e098b675fe77e2dc66cba7246a2ef2381f33a0f363c13 ;;
	linux-aarch64)
		bun_sha=baa6bb36f51d6e58561e02bbea825038a9df454f673d6d776e8bbf86f8c7850e
		rust_sha=62688ed6e38d7331725d3d7d6029811188350be85d74f07f6edf22929a8a9125 ;;
	darwin-aarch64)
		bun_sha=c240d7f0ccb90c263a849fcdb09b7ee62630d921348ed6aafda86b9d577bc510
		rust_sha=217d1f3386b158fa54c14e234bf59b060abfb955d511e2603e94ace0467796f8 ;;
esac
bun_asset=bun-$platform-$arch
download "https://github.com/oven-sh/bun/releases/download/bun-v1.4.4/$bun_asset.zip" "$bun_asset-1.4.4.zip" "$bun_sha"
mkdir -p "$toolchain/bun"
unzip -qo "$cache/$bun_asset-1.4.4.zip" -d "$toolchain/bun"
bun_bin=$toolchain/bun/$bun_asset

# These tarball hashes are from Kitware's cmake-3.30.5-SHA-256.txt.
# Upstream Bun pins the Linux .sh installers, not the tar.gz archives.
if [ "$os" = Linux ]; then
	cmake_asset=cmake-3.30.5-linux-$cpu
	case $arch in
		x64) cmake_sha=f747d9b23e1a252a8beafb4ed2bc2ddf78cff7f04a8e4de19f4ff88e9b51dc9d ;;
		aarch64) cmake_sha=da7dead2c92c1747b40d506d7f7d68590f5bab175316d2e7af73e48a2e417e48 ;;
	esac
	cmake_bin=$toolchain/cmake/bin
else
	cmake_asset=cmake-3.30.5-macos-universal
	cmake_sha=3d603e507c7579b13518ef752b4ffcf3ed479fba80ee171d7d85da8153e869d0
	cmake_bin=$toolchain/cmake/CMake.app/Contents/bin
fi
download "https://github.com/Kitware/CMake/releases/download/v3.30.5/$cmake_asset.tar.gz" "$cmake_asset.tar.gz" "$cmake_sha"
mkdir -p "$toolchain/cmake"
tar -xzf "$cache/$cmake_asset.tar.gz" --strip-components=1 -C "$toolchain/cmake"

if [ "$os" = Linux ]; then
	case $arch in
		x64)
			llvm_arch=X64; deb_arch=amd64; deb_base=https://archive.ubuntu.com/ubuntu
			llvm_sha=832aeb58d105de1cabc7b982dd2c65de0610f7377df48ae8fc2dd8e97420a15c
			icu_sha=58a154f6307289813da2276f900498ef536ae7c0522d2cf31a3c3c5cf62dfd9a ;;
		aarch64)
			llvm_arch=ARM64; deb_arch=arm64; deb_base=https://ports.ubuntu.com/ubuntu-ports
			llvm_sha=3fbaaa6a1f147557a4095b9911f8dc2d4c745a11863982f76ee20e248c190a80
			icu_sha=ac68372cf4a976e6a206858fd9b28c68e49d37d650b9b8653270038a6e7bc174 ;;
	esac
	llvm_root=LLVM-23.1.1-Linux-$llvm_arch
	download "https://github.com/llvm/llvm-project/releases/download/llvmorg-23.1.1/$llvm_root.tar.xz" "$llvm_root.tar.xz" "$llvm_sha"
	llvm_dir=$toolchain/llvm
	mkdir -p "$llvm_dir"
	# Match the official Bun CI image's selective extraction, not the full
	# LLVM/Flang/MLIR/LLDB development distribution (many GB unpacked).
	if [ ! -f "$llvm_dir/.bun-llvm-23.1.1-complete" ]; then
		set -- "$llvm_root/lib/clang/23"
		for program in clang-23 clang clang++ clang-cl clang-cpp clang-format clang-tidy \
			lld ld.lld ld64.lld lld-link wasm-ld llvm-ar llvm-ranlib llvm-lib llvm-dlltool \
			llvm-objcopy llvm-strip llvm-install-name-tool llvm-bitcode-strip llvm-nm \
			llvm-readobj llvm-readelf llvm-objdump llvm-otool llvm-size llvm-strings \
			llvm-cxxfilt llvm-undname llvm-symbolizer llvm-addr2line llvm-dwarfdump \
			llvm-config llvm-cov llvm-profdata dsymutil llvm-lipo llvm-rc llvm-windres \
			llvm-mt llvm-ml llvm-cvtres llvm-pdbutil; do
			set -- "$@" "$llvm_root/bin/$program"
		done
		tar -xJf "$cache/$llvm_root.tar.xz" --strip-components=1 -C "$llvm_dir" "$@"
		touch "$llvm_dir/.bun-llvm-23.1.1-complete"
	fi
	icu_asset=libicu70_70.1-2_$deb_arch.deb
	download "$deb_base/pool/main/i/icu/$icu_asset" "$icu_asset" "$icu_sha"
	dpkg-deb -x "$cache/$icu_asset" "$toolchain/icu"
	icu_lib=$toolchain/icu/usr/lib/$cpu-linux-gnu
	LD_LIBRARY_PATH=$icu_lib${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}
	export LD_LIBRARY_PATH
else
	llvm_dir=
	for formula in llvm@23 llvm; do
		candidate=$(brew --prefix "$formula" 2>/dev/null) || continue
		[ -x "$candidate/bin/clang" ] || continue
		candidate_version=$("$candidate/bin/clang" --version | sed -n 's/.*clang version \([0-9][0-9.]*\).*/\1/p' | head -n 1)
		if printf '%s\n' "$candidate_version" | awk -F. 'NF == 3 && $1 == 23 && $2 == 1 && $3 >= 0 && $3 < 99 { ok=1 } END { exit !ok }'; then
			llvm_dir=$candidate
			break
		fi
	done
	[ -n "$llvm_dir" ] || fail 'Install official Homebrew llvm@23 (or llvm only if it supplies LLVM 23.1.x).'
	# Homebrew ships lld separately. Bun's explicit LLVM root searches only
	# that root's bin directory, so combine the tools locally, never brew link.
	lld_dir=
	for formula in lld@23 lld; do
		candidate=$(brew --prefix "$formula" 2>/dev/null) || continue
		[ -x "$candidate/bin/ld64.lld" ] || continue
		candidate_version=$("$candidate/bin/ld64.lld" --version | sed -n 's/.*LLD \([0-9][0-9.]*\).*/\1/p' | head -n 1)
		if printf '%s\n' "$candidate_version" | awk -F. 'NF == 3 && $1 == 23 && $2 == 1 && $3 >= 0 && $3 < 99 { ok=1 } END { exit !ok }'; then
			lld_dir=$candidate
			break
		fi
	done
	# Older combined LLVM formulae may still provide the linker themselves.
	if [ -z "$lld_dir" ] && [ -x "$llvm_dir/bin/ld64.lld" ]; then
		candidate_version=$("$llvm_dir/bin/ld64.lld" --version | sed -n 's/.*LLD \([0-9][0-9.]*\).*/\1/p' | head -n 1)
		if printf '%s\n' "$candidate_version" | awk -F. 'NF == 3 && $1 == 23 && $2 == 1 && $3 >= 0 && $3 < 99 { ok=1 } END { exit !ok }'; then lld_dir=$llvm_dir; fi
	fi
	[ -n "$lld_dir" ] || fail 'Install official Homebrew lld@23 if available, otherwise lld; its version must be 23.1.x.'
	mkdir -p "$toolchain/macos-llvm/bin"
	for program in "$llvm_dir/bin/"*; do
		[ -f "$program" ] || continue
		ln -sf "$program" "$toolchain/macos-llvm/bin/${program##*/}"
	done
	# Preserve relative resource lookup for clang and llvm-config as well.
	for resource in lib include share; do
		[ ! -d "$llvm_dir/$resource" ] || ln -sfn "$llvm_dir/$resource" "$toolchain/macos-llvm/$resource"
	done
	ln -sf "$lld_dir/bin/ld64.lld" "$toolchain/macos-llvm/bin/ld64.lld"
	llvm_dir=$toolchain/macos-llvm
fi
[ -x "$llvm_dir/bin/clang" ] || fail "LLVM compiler missing at $llvm_dir/bin/clang; install llvm@23 on macOS."
llvm_version=$("$llvm_dir/bin/clang" --version | sed -n 's/.*clang version \([0-9][0-9.]*\).*/\1/p' | head -n 1)
printf '%s\n' "$llvm_version" | awk -F. 'NF == 3 && $1 == 23 && $2 == 1 && $3 >= 0 && $3 < 99 { ok=1 } END { exit !ok }' || fail "LLVM 23.1.x required; found $llvm_version."
if [ "$os" = Linux ]; then
	"$llvm_dir/bin/ld.lld" --version >/dev/null || fail 'The LLVM linker cannot run; check its runtime library dependencies.'
fi

if [ "$os" = Darwin ]; then
	for cross_tool in ld64.lld llvm-strip dsymutil; do
		[ -x "$llvm_dir/bin/$cross_tool" ] || fail "Missing native macOS LLVM tool: $cross_tool"
		"$llvm_dir/bin/$cross_tool" --version >/dev/null || fail "Native macOS LLVM tool cannot run: $cross_tool"
	done
	clang_resources=$("$llvm_dir/bin/clang" -print-resource-dir)
	[ -f "$clang_resources/include/stddef.h" ] || fail "Missing clang resource headers: $clang_resources/include"
fi

if [ "$os" = Linux ]; then rust_host=$cpu-unknown-linux-gnu; else rust_host=$cpu-apple-darwin; fi
rustup_version=1.29.4
rustup_asset="rustup-init-$rustup_version-$rust_host"
CARGO_HOME=$toolchain/cargo
RUSTUP_HOME=$toolchain/rustup
export CARGO_HOME RUSTUP_HOME
if ! "$CARGO_HOME/bin/rustup" --version 2>/dev/null | grep -Fq "rustup $rustup_version "; then
	download "https://static.rust-lang.org/rustup/archive/$rustup_version/$rust_host/rustup-init" "$rustup_asset" "$rust_sha"
	chmod +x "$cache/$rustup_asset"
	"$cache/$rustup_asset" -y --no-modify-path --profile minimal --default-toolchain none
fi
export RUSTUP_TOOLCHAIN="$rust_channel"
"$CARGO_HOME/bin/rustup" toolchain install "$RUSTUP_TOOLCHAIN" --no-self-update --profile minimal --component rust-src
"$CARGO_HOME/bin/rustc" --version
"$bun_bin/bun" --version
"$cmake_bin/cmake" --version
# Quote absolute paths for POSIX sh, including embedded single quotes.
quote() { printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"; }
{
	printf '# Generated by bun-source-bootstrap.sh; source before building.\n'
	if [ "$os" = Darwin ]; then
		printf 'export SDKROOT=%s\n' "$(quote "$macos_sdk")"
	fi
	printf 'export BUN_TOOLCHAIN_LLVM=%s\n' "$(quote "$llvm_dir")"
	printf 'export CARGO_HOME=%s\n' "$(quote "$CARGO_HOME")"
	printf 'export RUSTUP_HOME=%s\n' "$(quote "$RUSTUP_HOME")"
	printf 'export RUSTUP_TOOLCHAIN=%s\n' "$(quote "$RUSTUP_TOOLCHAIN")"
	printf 'export BUN_BUILD_CACHE_DIR=%s\n' "$(quote "$BUN_WORK/build-cache")"
	# shellcheck disable=SC2016 # Preserve caller PATH expansion in generated env.
	printf 'export PATH=%s:"$PATH"\n' "$(quote "$bun_bin:$cmake_bin:$llvm_dir/bin:$CARGO_HOME/bin:$toolchain/nasm/bin")"
	if [ "$os" = Linux ]; then
		# shellcheck disable=SC2016 # Preserve caller runtime path expansion.
		printf 'export LD_LIBRARY_PATH=%s${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}\n' "$(quote "$icu_lib")"
	fi
} > "$BUN_WORK/toolchain.env.tmp"
mv "$BUN_WORK/toolchain.env.tmp" "$BUN_WORK/toolchain.env"
printf 'Source %s/toolchain.env before building Bun.\n' "$BUN_WORK"
