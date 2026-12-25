#!/bin/sh
# Native source -> trimmable Bun -> selected feature removal -> runtime archive.
# usage: bun-source-build.sh <stable-version> [prepare|build|all]
# Development requires explicit BUN_DEVELOPMENT_COMMIT (full SHA).
set -eu
version=${1:?usage: bun-source-build.sh <stable-version> [prepare|build|all]}
phase=${2:-all}
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$script_dir/lib.sh"
# shellcheck source=scripts/bun-source-config.sh
. "$script_dir/bun-source-config.sh"
bun_source_config "$version" "${BUN_DEVELOPMENT_COMMIT:-}" "${BUN_REMOVE:-}"
work=${BUN_WORK:-$PWD/.bun-source-work}
host=$(native_platform)
case "$host" in
linux-arm64) host=linux-aarch64 ;;
darwin-arm64) host=darwin-aarch64 ;;
esac
platform=${BUN_PLATFORM:-$host}
[ "$host" = "$platform" ] || { echo "Native build required: $host cannot build $platform" >&2; exit 1; }
mkdir -p "$work"
work=$(CDPATH='' cd -- "$work" && pwd)
source_dir="$work/source"
export BUN_PLATFORM="$platform"
patch="$script_dir/patches/bun-runtime-cli.patch"
verify_source_tree() {
	git -C "$source_dir" diff --binary --no-ext-diff HEAD >"$work/current-source.diff"
	cmp -s "$work/prepared-source.diff" "$work/current-source.diff" || {
		echo 'Tracked Bun source changed after prepare; use a fresh BUN_WORK and re-prepare' >&2
		exit 1
	}
}
case "$phase" in prepare | all)
	[ ! -e "$source_dir" ] || { echo "Use a fresh BUN_WORK: source directory already exists" >&2; exit 1; }
	git init -q "$source_dir"
	git -C "$source_dir" remote add origin https://github.com/oven-sh/bun.git
	git -C "$source_dir" fetch --depth=1 origin "$bun_ref"
	# Bun's tree has ~105k files: write them with one checkout worker per CPU.
	git -C "$source_dir" -c checkout.workers=0 checkout --detach FETCH_HEAD
	commit=$(git -C "$source_dir" rev-parse HEAD)
	[ -z "$bun_commit" ] || [ "$commit" = "$bun_commit" ] || { echo 'Source SHA mismatch' >&2; exit 1; }
	if ! grep -rq trimmable "$source_dir/scripts/build"; then
		echo "Source $bun_ref does not support trimmable builds. Stable defaults never silently fall back to canary. Explicitly opt into a supported development commit." >&2
		exit 1
	fi
	# Never fuzz-apply a changed patch. Future upstream versions must be reviewed.
	git -C "$source_dir" apply --check "$patch"
	git -C "$source_dir" apply "$patch"
	git -C "$source_dir" diff --binary --no-ext-diff HEAD >"$work/prepared-source.diff"
	printf '%s\n' "$bun_ref" >"$work/source-ref"
	printf '%s\n' "$commit" >"$work/source-commit"
	printf '%s\n' "$(sha256_of "$patch")" >"$work/patch-sha256"
	[ "$phase" != prepare ] || exit 0 ;;
build) ;;
*) echo 'Phase must be prepare, build, or all' >&2; exit 1 ;;
esac
[ "$(cat "$work/source-ref")" = "$bun_ref" ] || { echo 'Prepared source ref differs from requested ref' >&2; exit 1; }
[ "$(git -C "$source_dir" rev-parse HEAD)" = "$(cat "$work/source-commit")" ] || exit 1
[ "$(sha256_of "$patch")" = "$(cat "$work/patch-sha256")" ] || exit 1
verify_source_tree
if [ "$phase" = all ]; then
	BUN_WORK="$work" sh "$script_dir/bun-source-bootstrap.sh"
fi
if [ -f "$work/toolchain.env" ]; then
	# shellcheck source=/dev/null
	. "$work/toolchain.env"
fi
jobs=${BUN_BUILD_JOBS:-2}
case "$jobs" in '' | *[!0-9]* | 0) echo 'BUN_BUILD_JOBS must be positive' >&2; exit 1 ;; esac
BUN_CUSTOM_LINK_JOBS=${BUN_CUSTOM_LINK_JOBS:-$jobs}
case "$BUN_CUSTOM_LINK_JOBS" in '' | *[!0-9]* | 0 | 0*) echo 'BUN_CUSTOM_LINK_JOBS must be a positive integer without leading zeros' >&2; exit 1 ;; esac
export BUN_CUSTOM_LINK_JOBS
GIT_SHA=$(cat "$work/source-commit"); export GIT_SHA
bootstrap=${BUN_BOOTSTRAP_BUN:-bun}
case "$platform" in
	darwin-*) set -- --macos-lld=on --osx-deployment-target=13.0 ;;
	*) set -- ;;
esac
(
	cd "$source_dir"
	# Upstream prioritizes CI environment commits over GIT_SHA. Those commits
	# describe this recipe repository, not the separately checked-out Bun source.
	unset GITHUB_SHA BUILDKITE_COMMIT
	export GIT_SHA
	"$bootstrap" scripts/build.ts --profile=release --trimmable=on "--canary=$bun_canary" "-j$jobs" "$@"
)
verify_source_tree
full_bun=${BUN_SOURCE_BUN:-$source_dir/build/release/bun}
[ -x "$full_bun" ] || { echo "Source build executable missing: $full_bun (set BUN_SOURCE_BUN for a different build output path)" >&2; exit 1; }
(
	cd "$source_dir"
	unset GITHUB_SHA BUILDKITE_COMMIT
	USE_SYSTEM_BUN=1 "$full_bun" --expose-internals test \
		test/internal/build-cli-config-flags.test.ts \
		test/internal/macos-cross-config.test.ts \
		test/internal/build-trimmable-config.test.ts \
		test/bundler/compile-trim-runtime-refused-options.test.ts \
		test/js/bun/ffi/mh-execute-header.test.ts
)
"$full_bun" test "$script_dir/bun-source-mach-metadata.test.ts"
verify_source_tree
export BUN_SOURCE_REGRESSION_PASSED=1
export BUN_SOURCE_REF="$bun_ref"
export BUN_SOURCE_DIR="$source_dir"
case "$platform" in
	linux-*)
		BUN_HOST_GLIBC=$(getconf GNU_LIBC_VERSION); export BUN_HOST_GLIBC
		BUN_ELF_READELF=$(command -v llvm-readelf || command -v readelf); export BUN_ELF_READELF ;;
esac
BUN_SOURCE_COMMIT=$(cat "$work/source-commit"); export BUN_SOURCE_COMMIT
BUN_PATCH_SHA256=$(cat "$work/patch-sha256"); export BUN_PATCH_SHA256
out="$work/out"
stage="$work/stage"
name="bun-$platform"
mkdir -p "$out" "$stage/$name"
printf 'throw new Error("Reusable runtime native startup marker was not handled");\n' > "$work/entry.ts"
"$full_bun" "$script_dir/bun-source-trim.ts" "$work/entry.ts" "$stage/$name/bun" "$bun_remove" "$out/bun-$platform-provenance.json"
chmod +x "$stage/$name/bun"
cp "$source_dir/LICENSE.md" "$stage/$name/LICENSE.md"
cp "$out/bun-$platform-provenance.json" "$stage/$name/provenance.json"
verify_native_binary() {
	case "$platform" in
		darwin-*)
			arch=arm64
			[ "$(lipo -archs "$1")" = "$arch" ] || { echo 'Mach-O architecture mismatch' >&2; exit 1; }
			if codesign -d "$1" >"$work/signature-details" 2>&1; then
				codesign --verify --strict --verbose=2 "$1"
				BUN_NATIVE_SIGNATURE=verified
			else
				cat "$work/signature-details" >&2
				echo 'macOS signature inspection failed; ARM64 requires a valid ad-hoc signature' >&2
				exit 1
			fi ;;
		*) BUN_NATIVE_SIGNATURE=not-applicable ;;
	esac
	export BUN_NATIVE_SIGNATURE
	"$1" "$script_dir/bun-source-verify-native.ts" "$2" "$bun_ref" "$bun_remove" "$platform" check
}
verify_native_binary "$stage/$name/bun" "$stage/$name/provenance.json"
sh "$script_dir/bun-source-smoke.sh" "$stage/$name/bun" "$bun_remove"
"$stage/$name/bun" "$script_dir/bun-source-verify-native.ts" "$stage/$name/provenance.json" "$bun_ref" "$bun_remove" "$platform" stamp
cp "$stage/$name/provenance.json" "$out/bun-$platform-provenance.json"
asset="$out/bun-$bun_asset_version-$platform.tar.zst"
sh "$script_dir/pack.sh" "$stage" "$asset" "$name"
verify_extract "$asset" "$work/verify"
verify_native_binary "$work/verify/$name/bun" "$work/verify/$name/provenance.json"
sh "$script_dir/bun-source-smoke.sh" "$work/verify/$name/bun" "$bun_remove"
echo "Built and verified $asset"
