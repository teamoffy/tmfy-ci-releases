#!/bin/sh
# Generate sysext indexes from the matching base OS plus the new modules.
# Only the indexes are copied back; base kernel modules stay in the base OS.
# usage: build-module-indexes.sh <base module dir> <extension module dir> <work root> <kernel version>
set -eu
base=${1:?missing base module directory}
extension=${2:?missing extension module directory}
root=${3:?missing depmod work root}
kver=${4:?missing kernel version}
[ -s "$base/modules.dep" ] && [ -d "$base/kernel" ] || {
	echo 'Cannot generate safe extension indexes without the matching Flatcar base modules' >&2
	exit 1
}
modules="$root/usr/lib/modules/$kver"
mkdir -p "$modules"
ln -s usr/lib "$root/lib"
cp -a "$base/." "$modules/"
rm -rf "$modules/build" "$modules/source"
# Copy only new modules. make install may have generated incomplete indexes;
# those must not replace the base modules.order or modules.builtin metadata.
cp -a "$extension/extra" "$modules/"
depmod -b "$root" "$kver"
grep -Eq '^extra/.*zfs\.ko(\.(xz|zst|gz))?:' "$modules/modules.dep" || {
	echo 'Combined module index does not contain ZFS' >&2
	exit 1
}
# Every existing base module must still be discoverable after the merge.
awk -F: '{print $1}' "$base/modules.dep" | LC_ALL=C sort -u >"$root/base-modules"
awk -F: '{print $1}' "$modules/modules.dep" | LC_ALL=C sort -u >"$root/combined-modules"
LC_ALL=C comm -23 "$root/base-modules" "$root/combined-modules" >"$root/missing-modules"
[ ! -s "$root/missing-modules" ] || {
	echo 'Combined module index lost base modules:' >&2
	cat "$root/missing-modules" >&2
	exit 1
}
# This resolves dependency paths without loading a module into the CI kernel.
modprobe --show-depends -d "$root" -S "$kver" zfs >"$root/zfs-dependencies"
grep -q '/extra/.*zfs\.ko' "$root/zfs-dependencies"
for index in "$modules"/modules.*; do
	[ ! -f "$index" ] || cp "$index" "$extension/"
done
