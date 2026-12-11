#!/bin/sh
# Capture the apt package closure `playwright install-deps chromium webkit`
# resolves on an ubuntu runner as a tar.zst of .deb files. The closure is
# resolved against an empty dpkg status, so it includes packages the builder
# already has; every non-base dependency is pinned in the bundle, so consumers
# on the same ubuntu release `dpkg -i` it — no apt index or archive traffic.
#
# usage: playwright-deps-repack.sh <playwright-version>
# env:
#   PW_DEPS_WORK      work dir (default .pw-deps-work)
#   PW_DEPS_PLATFORM  platform token override (default ubuntu-<VERSION_ID>-<arch>)
set -eu
version="${1:?usage: playwright-deps-repack.sh <playwright-version>}"
work="${PW_DEPS_WORK:-$PWD/.pw-deps-work}"
out="$work/out"
debs="$work/debs"

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$script_dir/lib.sh"

require_linux playwright-deps-repack.sh "playwright's deb set is linux-only"
case "$(uname -m)" in
x86_64) arch=x64 ;;
aarch64) arch=arm64 ;;
*) echo "playwright-deps-repack.sh: unsupported arch $(uname -m)" >&2; exit 2 ;;
esac
# The bundle is only valid for the ubuntu release it was captured on — package
# names (e.g. libasound2 vs libasound2t64) and versions differ across releases.
# shellcheck disable=SC1091
. /etc/os-release
[ "${ID:-}" = ubuntu ] || {
	echo "playwright-deps-repack.sh: needs an ubuntu host (got ${ID:-?})" >&2
	exit 2
}
platform="${PW_DEPS_PLATFORM:-ubuntu-${VERSION_ID}-${arch}}"
[ "$platform" = "ubuntu-${VERSION_ID}-${arch}" ] || {
	echo "playwright-deps-repack.sh: target $platform does not match host ubuntu-${VERSION_ID}-${arch}" >&2
	exit 2
}

ensure_cmds npm zstd

rm -rf "$work"
mkdir -p "$out" "$debs" "$work/bin"

# Resolve against the archive state at build time, not the image-baked lists.
sudo apt-get -yqq update

# Playwright's dry run performs `apt-get install -s` with the exact package
# list without changing the system. A shim records that request; the real
# apt-get still runs so missing-package reports behave normally.
real_apt_get=$(command -v apt-get)
cat >"$work/bin/apt-get" <<EOF
#!/bin/sh
if [ "\${1:-}" = install ]; then
	shift
	for arg in "\$@"; do
		case "\$arg" in
		-* | *[!a-z0-9+.:-]*) ;;
		*) printf '%s\n' "\$arg" >>"$work/requested.txt" ;;
		esac
	done
fi
exec "$real_apt_get" "\$@"
EOF
chmod +x "$work/bin/apt-get"
PATH="$work/bin:$PATH" npx --yes "playwright@$version" install-deps --dry-run chromium webkit >/dev/null || true
[ -s "$work/requested.txt" ] || {
	echo "playwright-deps-repack.sh: install-deps --dry-run resolved no packages" >&2
	exit 1
}
sort -u -o "$work/requested.txt" "$work/requested.txt"

# Resolve the request as if nothing were installed, so apt expands the full
# runtime closure itself — including packages the builder already has — and
# chooses one provider per virtual dependency and one alternative per group.
# apt-cache depends cannot be used here: it lists every possible solution,
# which over-covers with conflicting providers and unrelated packages.
empty_status="$work/empty-status"
: >"$empty_status"
# shellcheck disable=SC2046
apt_install_plan "$empty_status" $(cat "$work/requested.txt") >"$work/closure.txt"

# Drop the distro base packages every same-release image carries. Downloading
# the remainder covers dependencies the builder already had, so a consumer
# image that drops them or carries newer versions still gets the complete,
# version-pinned set.
: >"$work/bundle.txt"
while IFS= read -r package; do
	apt_base_package "$package" || printf '%s\n' "$package" >>"$work/bundle.txt"
done <"$work/closure.txt"
[ -s "$work/bundle.txt" ] || {
	echo "playwright-deps-repack.sh: dependency closure is empty" >&2
	exit 1
}

# Fetch every closure package at its resolved candidate version. Download-only
# apt installs would leave out packages already present on the builder; this is
# the capture path that closes that gap.
(
	cd "$debs"
	# shellcheck disable=SC2046
	apt-get download $(cat "$work/bundle.txt")
)

stage="$work/stage"
mkdir -p "$stage/debs"
set -- "$debs"/*.deb
[ -f "$1" ] || {
	echo "playwright-deps-repack.sh: dependency closure downloaded no debs" >&2
	exit 1
}
count=$#
expected=$(awk 'END { print NR }' "$work/bundle.txt")
[ "$count" -eq "$expected" ] || {
	echo "playwright-deps-repack.sh: downloaded $count debs for $expected closure packages" >&2
	exit 1
}
mv "$@" "$stage/debs/"

asset="$out/playwright-deps-${version}-${platform}.tar.zst"
sh "$script_dir/pack.sh" "$stage" "$asset" debs

# Verify the archive survives a fresh extract and every member is a real deb.
verify="$work/verify"
verify_extract "$asset" "$verify"
[ "$(find "$verify/debs" -name '*.deb' | wc -l)" -eq "$count" ] || {
	echo "playwright-deps-repack.sh: repacked archive lost debs" >&2
	exit 1
}
for deb in "$verify"/debs/*.deb; do
	dpkg-deb --field "$deb" Package >/dev/null
done

echo "mirrored $asset ($count debs)"
