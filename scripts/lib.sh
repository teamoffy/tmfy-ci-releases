# shellcheck shell=sh
# Shared helpers for the build/release scripts — source, don't execute:
#   script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
#   # shellcheck source=/dev/null
#   . "$script_dir/lib.sh"

# sha256_of <file> — print the sha256 hex digest (sha256sum or macOS shasum).
sha256_of() {
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum -- "$1" | cut -d ' ' -f1
	else
		shasum -a 256 -- "$1" | cut -d ' ' -f1
	fi
}

# sha512_of <file> — print the sha512 hex digest.
sha512_of() {
	if command -v sha512sum >/dev/null 2>&1; then
		sha512sum -- "$1" | cut -d ' ' -f1
	else
		shasum -a 512 -- "$1" | cut -d ' ' -f1
	fi
}

# check_sha <file> [expected-sha256] — die on mismatch; no-op when unset/empty.
check_sha() {
	[ -n "${2:-}" ] || return 0
	actual=$(sha256_of "$1")
	if [ "$2" != "$actual" ]; then
		echo "check_sha: checksum mismatch for $1: expected $2, got $actual" >&2
		exit 1
	fi
}

# fetch <url> <dest> [expected-sha256] — download with retries, verify the
# optional checksum, and log "sha256  <url-basename>" to $UPSTREAM_SHA_LOG if set.
fetch() {
	curl -fsSL --retry 3 -o "$2" "$1"
	check_sha "$2" "${3:-}"
	if [ -n "${UPSTREAM_SHA_LOG:-}" ]; then
		echo "$(sha256_of "$2")  $(basename -- "$1")" >>"$UPSTREAM_SHA_LOG"
	fi
}

# fetch_flatcar <artifact-url> <dest> — download a Flatcar release artifact and
# verify it against the published <url>.DIGESTS sidecar (sha512 section). The
# .DIGESTS file groups digests under "# SHA512 DIGESTS" style headers, so the
# awk tracks which digest family it is reading. Logs the file's sha256 to
# $UPSTREAM_SHA_LOG when set (what we ship), independent of the sha512 check.
fetch_flatcar() {
	digests=$(mktemp "${TMPDIR:-/tmp}/flatcar-digests.XXXXXX")
	curl -fsSL --retry 3 -o "$digests" "$1.DIGESTS"
	expected=$(awk -v artifact="${1##*/}" '
		/^#/ { sha512 = tolower($0) ~ /sha512/; next }
		sha512 && $2 == artifact && length($1) == 128 && $1 !~ /[^0-9a-f]/ { print $1; found++ }
		END { if (found != 1) exit 1 }
	' "$digests")
	rm -f "$digests"
	curl -fsSL --retry 3 -o "$2" "$1"
	actual=$(sha512_of "$2")
	if [ "$actual" != "$expected" ]; then
		echo "fetch_flatcar: sha512 mismatch for $1: expected $expected, got $actual" >&2
		exit 1
	fi
	if [ -n "${UPSTREAM_SHA_LOG:-}" ]; then
		echo "$(sha256_of "$2")  $(basename -- "$1")" >>"$UPSTREAM_SHA_LOG"
	fi
}

# ncpu — processor count for parallel builds.
ncpu() { getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4; }

# pg_version_key <version> — comparable key for a PostgreSQL X.Y version; a
# bare major means X.0 (its lower bound).
pg_version_key() {
	printf '%s\n' "$1" | awk -F. '{ printf "%.0f\n", $1 * 10000 + (NF > 1 ? $2 : 0) + 0 }'
}

# pg_version_max_key <version> — comparable upper-bound key for a PostgreSQL
# version; a bare major caps every minor of that major (X.9999).
pg_version_max_key() {
	printf '%s\n' "$1" | awk -F. '{ printf "%.0f\n", $1 * 10000 + (NF > 1 ? $2 : 9999) + 0 }'
}

# timescaledb_pg_bounds — read timescaledb .github/ci_settings.py from stdin.
# Prints "MIN MAX" for the Linux-tested major lines named in PG_LATEST, using
# each line's EARLIEST/LATEST bounds. That file is the upstream declaration of
# the oldest buildable and newest supported PostgreSQL per major (e.g. 2.32.0
# caps PG 18 at 18.6; 2.32.1+ allows 18.7). PG<N>_LATEST_WIN is Windows-only.
timescaledb_pg_bounds() {
	awk '
	function key(v, a) {
		split(v, a, ".")
		return a[1] * 10000 + (2 in a ? a[2] : 0)
	}
	/^PG[0-9]+_EARLIEST[[:space:]]*=[[:space:]]*"[0-9]+\.[0-9]+"/ {
		line = $0
		sub(/^PG/, "", line)
		major = line
		sub(/_.*/, "", major)
		v = $0
		sub(/^[^"]*"/, "", v)
		sub(/".*/, "", v)
		earliest[major] = v
		next
	}
	/^PG[0-9]+_LATEST[[:space:]]*=[[:space:]]*"[0-9]+\.[0-9]+"/ {
		line = $0
		sub(/^PG/, "", line)
		major = line
		sub(/_.*/, "", major)
		v = $0
		sub(/^[^"]*"/, "", v)
		sub(/".*/, "", v)
		latest[major] = v
		next
	}
	/^PG_LATEST[[:space:]]*=/ {
		declared = $0
	}
	END {
		if (declared != "") {
			n = split(declared, tokens, /[^A-Za-z0-9_]+/)
			for (i = 1; i <= n; i++) {
				if (tokens[i] !~ /^PG[0-9]+_LATEST$/) continue
				major = tokens[i]
				sub(/^PG/, "", major)
				sub(/_LATEST$/, "", major)
				if (major in latest) use[major] = 1
			}
		} else {
			for (major in latest) use[major] = 1
		}
		min = ""
		max = ""
		for (major in use) {
			if (major in earliest) {
				v = earliest[major]
				if (min == "" || key(v) < key(min)) min = v
			}
			v = latest[major]
			if (max == "" || key(v) > key(max)) max = v
		}
		if (min == "" || max == "") exit 1
		print min, max
	}'
}

# pgvector_pg_bounds — read pgvector README.md from stdin. Its install line
# declares the minimum major ("supports Postgres 15+"); pgvector has no upper
# bound. Prints "MIN -" where "-" means unbounded above.
pgvector_pg_bounds() {
	awk '
		match($0, /supports Postgres [0-9]+\+/) {
			v = substr($0, RSTART, RLENGTH)
			sub(/^supports Postgres /, "", v)
			sub(/\+$/, "", v)
			print v ".0 -"
			found = 1
			exit
		}
		END { if (!found) exit 1 }
	'
}

# vchord_pg_bounds — read PGSTY vchord release asset names from stdin. A PG
# major is supported when both Linux zips (x86_64 and aarch64) exist, which is
# exactly what postgres-build.sh consumes. Prints "MIN MAX" as bare majors so
# every minor of that major is allowed.
vchord_pg_bounds() {
	_vpb_majors=$(awk '
		/^postgresql-[0-9]+-vchord_.*_(x86_64|aarch64)-linux-gnu\.zip$/ {
			line = $0
			sub(/^postgresql-/, "", line)
			major = line
			sub(/-.*/, "", major)
			if ($0 ~ /_x86_64-linux-gnu\.zip$/) arch = "x86_64"
			else arch = "aarch64"
			seen[major SUBSEP arch] = 1
			majors[major] = 1
		}
		END {
			for (major in majors) {
				if ((major SUBSEP "x86_64") in seen && (major SUBSEP "aarch64") in seen) print major + 0
			}
		}' | sort -n)
	[ -n "$_vpb_majors" ] || return 1
	printf '%s %s\n' \
		"$(printf '%s\n' "$_vpb_majors" | head -1)" \
		"$(printf '%s\n' "$_vpb_majors" | tail -1)"
}

# Drafts (including cancelled first uploads) are not available to consumers.
published_release_tags() {
	gh api "repos/$1/releases?per_page=100" --paginate \
		--jq '.[] | select((.draft | not) and .published_at) | .tag_name'
}

# native_platform — canonical release target for a supported native host.
native_platform() {
	case "$(uname -s)-$(uname -m)" in
	Linux-x86_64) echo linux-x64 ;;
	Linux-aarch64) echo linux-arm64 ;;
	Darwin-arm64) echo darwin-arm64 ;;
	*) echo "unsupported native host: $(uname -s)-$(uname -m)" >&2; return 1 ;;
	esac
}

# require_native_platform <script-name> <target> — builds and native smoke
# tests must run on the target host, otherwise the asset can be mislabeled.
require_native_platform() {
	native_target=$(native_platform) || return 1
	[ "$2" = "$native_target" ] || {
		printf '%s: target %s does not match native host %s\n' "$1" "$2" "$native_target" >&2
		return 1
	}
}

# Only the four library recipes opt into cross compilation. All other
# host/target combinations retain the native gate before any side effects.
library_build_os() {
	case "$(native_platform):$2" in
	linux-arm64:darwin-arm64) echo cross ;;
	*)
		require_native_platform "$1" "$2" || return 1
		case "$2" in darwin-*) echo macos ;; *) echo linux ;; esac ;;
	esac
}

# require_linux <script-name> <why> — stop unless the host is Linux. The server
# products only ever ship to Linux runners, so a macOS run would exercise a
# different code path than CI for no benefit.
require_linux() {
	[ "$(uname -s)" = Linux ] || {
		printf '%s: Linux only (%s). Host is %s.\n' "$1" "$2" "$(uname -s)" >&2
		exit 1
	}
}

# apt_update [apt-get option]... — refresh apt's package lists, unless an earlier
# step of the same CI job already did (gcc16-cache sets TMFY_APT_UPDATED).
# shellcheck disable=SC2120 # the apt-get options are optional
apt_update() {
	[ "${TMFY_APT_UPDATED:-}" != true ] || return 0
	sudo apt-get "$@" update
}

# untar_gz <archive> [tar option]... — extract a .tar.gz, using pigz on Linux
# where installed to read, decompress and checksum in parallel.
untar_gz() {
	_archive=$1
	shift
	if [ "$(uname -s)" = Linux ] && command -v pigz >/dev/null 2>&1; then
		tar -I pigz -xf "$_archive" "$@"
	else
		tar -xzf "$_archive" "$@"
	fi
}

# check_glibc_floor <dir> <floor> — fail unless every ELF file under <dir> loads
# on a distro with glibc <floor> and that distro's libstdc++. Floors: 2.39
# (Ubuntu 24.04) and 2.43 (Ubuntu 26.04).
# It reads the ELF version requirements, so the architecture may be foreign.
check_glibc_floor() {
	case "$2" in
	2.39) _glibcxx=3.4.33 _cxxabi=1.3.15 ;;
	2.43) _glibcxx=99 _cxxabi=99 ;; # the newest build host
	*) echo "check_glibc_floor: unknown glibc floor '$2'" >&2; return 1 ;;
	esac
	find "$1" -type f | {
		_floor_status=0
		_readelf=
		_magic=$(printf '\177ELF')
		while IFS= read -r _file; do
			head -c 4 "$_file" | LC_ALL=C grep -q "^$_magic" || continue
			if [ -z "$_readelf" ]; then
				_readelf=$(command -v readelf || command -v llvm-readelf) || {
					if [ "$(uname -s)" = Linux ]; then
						echo 'check_glibc_floor: readelf or llvm-readelf is required' >&2
						exit 1
					fi
					echo 'check_glibc_floor: skipped, no readelf on this host' >&2
					exit 0
				}
			fi
			_versions=$("$_readelf" -V -W "$_file") || {
				echo "check_glibc_floor: cannot read $_file" >&2
				_floor_status=1
				continue
			}
			printf '%s\n' "$_versions" |
				awk -v file="$_file" -v glibc="$2" -v glibcxx="$_glibcxx" -v cxxabi="$_cxxabi" '
					function newer(version, max,   a, b, i) {
						split(version, a, ".")
						split(max, b, ".")
						for (i = 1; i <= 3; i++)
							if (a[i] + 0 != b[i] + 0) return a[i] + 0 > b[i] + 0
						return 0
					}
					# Only requirements count; a library also lists what it defines.
					/^Version [a-z]+ section/ { needs = /^Version needs / }
					needs && match($0, /Name: [^ ]+/) {
						name = substr($0, RSTART + 6, RLENGTH - 6)
						version = name
						sub(/^[A-Z]+_/, "", version)
						bad = 0
						if (name ~ /^GLIBC_[0-9]/) bad = newer(version, glibc)
						# Loader feature markers carry no version number of their own.
						else if (name == "GLIBC_ABI_DT_RELR") bad = newer("2.36", glibc)
						else if (name ~ /^GLIBC_ABI_/) bad = newer("2.42", glibc)
						else if (name ~ /^GLIBCXX_[0-9]/) bad = newer(version, glibcxx)
						else if (name ~ /^CXXABI_[0-9]/) bad = newer(version, cxxabi)
						if (bad) {
							printf "check_glibc_floor: %s needs %s, above the glibc %s floor\n", file, name, glibc
							failed = 1
						}
					}
					END { exit failed }
				' >&2 || _floor_status=1
		done
		exit "$_floor_status"
	}
}

# ensure_cmds <cmd>... — install anything missing (apt on Linux, brew on macOS).
# The runner images already carry most of these; this is for local runs.
ensure_cmds() {
	missing=
	for c in "$@"; do
		command -v "$c" >/dev/null 2>&1 || missing="$missing $c"
	done
	[ -n "$missing" ] || return 0
	if [ "$(uname -s)" = Linux ]; then
		sudo apt-get update
		# shellcheck disable=SC2086
		sudo apt-get install -y --no-install-recommends $missing
	else
		# shellcheck disable=SC2086
		brew install $missing
	fi
}

setup_cpu_baseline() {
	CPU_BASELINE_RUST_FEATURES=
	case "$1:${2:-}" in
	linux-x64:)
		CPU_BASELINE=x86-64-v3+pclmul+aes
		CPU_BASELINE_FLAGS="-march=x86-64-v3 -mpclmul -maes -mtune=generic"
		CPU_BASELINE_RUST_CPU=x86-64-v3
		CPU_BASELINE_RUST_FEATURES=+pclmulqdq,+aes
		;;
	linux-arm64:)
		CPU_BASELINE=armv8-a
		CPU_BASELINE_FLAGS="-march=armv8-a -mtune=generic"
		CPU_BASELINE_RUST_CPU=generic
		;;
	darwin-arm64:)
		CPU_BASELINE=apple-m1
		CPU_BASELINE_FLAGS="-mcpu=apple-m1"
		CPU_BASELINE_RUST_CPU=apple-m1
		;;
	*)
		printf 'unsupported CPU baseline platform/profile: %s %s\n' "$1" "${2:-}" >&2
		return 1
		;;
	esac
	CFLAGS="${CFLAGS:--O3} $CPU_BASELINE_FLAGS"
	CXXFLAGS="${CXXFLAGS:--O3} $CPU_BASELINE_FLAGS"
	export CPU_BASELINE CPU_BASELINE_FLAGS CPU_BASELINE_RUST_CPU CPU_BASELINE_RUST_FEATURES CFLAGS CXXFLAGS
}

# install_pinned_mold — select the verified upstream linker for this host.
# GCC 16's libatomic_asneeded.so uses linker scripts newer than Ubuntu 26.04's
# packaged mold supports. On macOS, Clang looks for the ld64.mold entry point.
MOLD_VERSION=3.1.0

install_pinned_mold() {
	# The Linux distribution selects its Mach-O backend by argv[0].
	mold_name=${1:-ld.mold}
	case "$(uname -s)-$(uname -m)" in
	Linux-x86_64)
		mold_target=x86_64-linux
		mold_sha=9254744b9abdc64614d3a1fdd9b651344f5e41d2519e1a17dc41ff65a37bd76d
		;;
	Linux-aarch64)
		mold_target=aarch64-linux
		mold_sha=0d909d590c4e4bdba49722cf7a6c5afabc1475823d27e5af677eb58bb8f4118e
		;;
	Darwin-arm64)
		mold_target=arm64-macos
		mold_name=ld64.mold
		mold_sha=32602187f7f472116b528c996ff0f2b6ec86c0f63f2fc0aeb166e5006ac4ba30
		;;
	*)
		echo "install_pinned_mold: unsupported host $(uname -s)-$(uname -m)" >&2
		return 1
		;;
	esac
	mold_asset="mold-$MOLD_VERSION-$mold_target"
	mold_cache=${MOLD_CACHE_DIR:-${RUNNER_TEMP:-${XDG_CACHE_HOME:-$HOME/.cache}}/tmfy-mold}
	mkdir -p "$mold_cache/$mold_asset" || return 1
	mold_bin=$(CDPATH='' cd -- "$mold_cache/$mold_asset" && pwd) || return 1
	MOLD_LINKER="$mold_bin/$mold_name"
	if [ ! -x "$MOLD_LINKER" ]; then
		(
			mold_tmp=$(mktemp -d "$mold_bin/.install.XXXXXX") || exit 1
			trap 'rm -rf "$mold_tmp"' EXIT
			UPSTREAM_SHA_LOG=
			fetch "https://github.com/rui314/mold/releases/download/v$MOLD_VERSION/$mold_asset.tar.gz" \
				"$mold_tmp/mold.tar.gz" "$mold_sha" || exit 1
			tar -xzf "$mold_tmp/mold.tar.gz" -C "$mold_tmp" --strip-components=2 \
				"$mold_asset/bin/mold" || exit 1
			mv -f "$mold_tmp/mold" "$MOLD_LINKER"
		) || return 1
	fi
	case "$mold_name:$("$MOLD_LINKER" --version)" in
	"ld.mold:mold $MOLD_VERSION ("* | "ld64.mold:mold-macho $MOLD_VERSION ("*) ;;
	*) echo "install_pinned_mold: expected mold $MOLD_VERSION at $MOLD_LINKER" >&2; return 1 ;;
	esac
	export MOLD_LINKER PATH="$mold_bin:$PATH"
}

# install_gcc16 — install the Ubuntu gcc-16/g++-16 toolchain through a cached,
# parallel deb fetch. apt only resolves the package URLs; the ~270 MB toolchain
# download runs over several curl connections and is reused across jobs when
# .github/actions/gcc16-cache restores GCC16_CACHE_DIR.
install_gcc16() {
	if command -v gcc-16 >/dev/null 2>&1 && command -v g++-16 >/dev/null 2>&1; then
		return 0
	fi
	_gcc16_cache="${GCC16_CACHE_DIR:-$HOME/.cache/tmfy-gcc16}"
	mkdir -p "$_gcc16_cache/partial"

	# Resolve the exact deb URLs and hashes without downloading the debs.
	apt-get --print-uris -y --no-install-recommends --no-upgrade \
		install gcc-16 g++-16 >"$_gcc16_cache/plan.txt" || return 1
	grep "^'" "$_gcc16_cache/plan.txt" | tr -d "'" |
		awk 'NF >= 3 { hash = (NF >= 4 ? $4 : "-"); print $1, $2, $3, hash }' \
		>"$_gcc16_cache/files.txt"
	if [ ! -s "$_gcc16_cache/files.txt" ]; then
		# apt thinks the packages are present; let it reconcile the install.
		sudo apt-get -o Acquire::Retries=3 install -y --no-install-recommends \
			--no-upgrade gcc-16 g++-16 >/dev/null || return 1
		command -v gcc-16 >/dev/null 2>&1 && command -v g++-16 >/dev/null 2>&1
		return
	fi

	# Drop debs that are no longer part of the resolved set.
	awk '{ print $2 }' "$_gcc16_cache/files.txt" >"$_gcc16_cache/expected.txt"
	find "$_gcc16_cache" -maxdepth 1 -name '*.deb' -type f | while IFS= read -r _deb; do
		grep -Fqx "${_deb##*/}" "$_gcc16_cache/expected.txt" || rm -f "$_deb"
	done
	rm -f "$_gcc16_cache"/*.part

	# apt's print-uris keeps the runner's mirror+file indirection. Expand it
	# against the mirror list so curl can try the next mirror when one is slow.
	_gcc16_mirror_list="${GCC16_MIRROR_LIST:-/etc/apt/apt-mirrors.txt}"
	_gcc16_mirrors="$_gcc16_cache/mirrors.txt"
	: >"$_gcc16_mirrors"
	if [ -r "$_gcc16_mirror_list" ]; then
		awk 'NF && $1 !~ /^#/ { print $1 }' "$_gcc16_mirror_list" >"$_gcc16_mirrors"
	fi
	[ -s "$_gcc16_mirrors" ] ||
		printf '%s\n' "https://archive.ubuntu.com/ubuntu/" >"$_gcc16_mirrors"

	export GCC16_CACHE_DIR="$_gcc16_cache"
	export GCC16_MIRRORS_FILE="$_gcc16_mirrors"
	# The single-quoted script below is expanded by the inner sh, not this one.
	# shellcheck disable=SC2016
	if ! timeout -k 30 "${GCC16_DOWNLOAD_TIMEOUT:-900}" \
		xargs -P "${GCC16_PARALLEL:-8}" -n 4 sh -c '
		url=$1 file=$2 size=$3 hash=$4
		algo=sha256
		[ "$hash" = "-" ] && hash=
		case "$hash" in
		SHA256:*) hash=${hash#SHA256:} ;;
		MD5Sum:*) algo=md5; hash=${hash#MD5Sum:} ;;
		*) [ "${#hash}" -eq 32 ] && algo=md5 ;;
		esac
		dest=$GCC16_CACHE_DIR/$file
		hash_file() {
			case "$algo" in
			md5)
				if command -v md5sum >/dev/null 2>&1; then
					md5sum "$1" | cut -d" " -f1
				else
					md5 -q "$1"
				fi
				;;
			*)
				if command -v sha256sum >/dev/null 2>&1; then
					sha256sum "$1" | cut -d" " -f1
				else
					shasum -a 256 "$1" | cut -d" " -f1
				fi
				;;
			esac
		}
		if [ -f "$dest" ] && [ "$(wc -c <"$dest" | tr -d " ")" = "$size" ] &&
			{ [ -z "$hash" ] || [ "$(hash_file "$dest")" = "$hash" ]; }; then
			exit 0
		fi
		case "$url" in
		file:*)
			[ "${url#file:}" = "$dest" ] && exit 0
			;;
		esac
		tmp=$dest.part
		fetch_deb() {
			_url=$1
			rm -f "$tmp"
			case "$_url" in
			file:*)
				cp "${_url#file:}" "$tmp"
				;;
			mirror+file:*apt-mirrors.txt*)
				_path=${_url#*apt-mirrors.txt}
				while IFS= read -r _mirror; do
					[ -n "$_mirror" ] || continue
					curl -fsSL --retry 1 --retry-delay 1 --retry-all-errors \
						--connect-timeout 15 --speed-limit 32768 --speed-time 15 \
						-o "$tmp" "${_mirror%/}$_path" && return 0
				done <"$GCC16_MIRRORS_FILE"
				return 1
				;;
			*)
				curl -fsSL --retry 1 --retry-delay 1 --retry-all-errors \
					--connect-timeout 15 --speed-limit 32768 --speed-time 15 \
					-o "$tmp" "$_url"
				;;
			esac
		}
		fetch_deb "$url" || exit 1
		if [ -n "$hash" ] && [ "$(hash_file "$tmp")" != "$hash" ]; then
			rm -f "$tmp"
			exit 1
		fi
		mv "$tmp" "$dest"
	' sh <"$_gcc16_cache/files.txt"; then
		echo "install_gcc16: parallel deb download failed" >&2
		return 1
	fi

	# Install from the cache. --no-download keeps apt from silently falling
	# back to a slow serial mirror if the cache is incomplete.
	sudo apt-get -o Acquire::Retries=3 -o Dir::Cache::archives="$_gcc16_cache" \
		-o APT::Keep-Downloaded-Packages=true \
		install -y --no-install-recommends --no-upgrade --no-download \
		gcc-16 g++-16 >/dev/null || return 1
	# apt creates root-owned lock/partial entries in the archives dir; hand the
	# cache back to the runner so actions/cache can archive it.
	sudo chown -R "$(id -u):$(id -g)" "$_gcc16_cache"
	rm -rf "$_gcc16_cache/lock" "$_gcc16_cache/partial"
	command -v gcc-16 >/dev/null 2>&1 && command -v g++-16 >/dev/null 2>&1
}

# setup_linux_toolchain — call after the script's apt install.
# Prefers gcc-16 (newest in 26.04, vs the 15.x default). Links via the pinned
# mold release; -static-libgcc keeps shipped .so's free of a libgcc_s runtime dep.
setup_linux_toolchain() {
	install_gcc16 || return 1
	export CC=gcc-16 CXX=g++-16
	install_pinned_mold || return 1
	export LDFLAGS="${LDFLAGS:+$LDFLAGS }-fuse-ld=mold -static-libgcc"
}

# setup_macos_toolchain — let the native compiler driver select Mach-O mold.
setup_macos_toolchain() {
	install_pinned_mold || return 1
	export LDFLAGS="${LDFLAGS:+$LDFLAGS }-fuse-ld=mold"
}

setup_darwin_cross() {
	apt_update
	sudo apt-get install -y --no-install-recommends build-essential clang-21 llvm-21 \
		cmake ninja-build perl python3 xz-utils zstd
	export PATH="/usr/lib/llvm-21/bin:$PATH"
	install_pinned_mold ld64.mold
	open_sdk=MacOSX26.5-open-sdk-c5f472a.tar.xz
	open_sdk_sha=8d47392136faf4d4052eec828c3efac8fed723e0361ae93f39f1b414a9f0018d
	fetch "https://github.com/tpoechtrager/osxcross-open-sdk/releases/download/c5f472a/$open_sdk" \
		"$1/$open_sdk" "$open_sdk_sha"
	tar -xf "$1/$open_sdk" -C "$1"
	DARWIN_SYSROOT=$(CDPATH='' cd -- "$1/MacOSX26.5.sdk" && pwd)
	[ -s "$DARWIN_SYSROOT/OpenSDK.json" ]
	export DARWIN_SYSROOT DARWIN_TARGET=arm64-apple-macos13.0
	export CC=clang CXX=clang++ AR=llvm-ar RANLIB=llvm-ranlib
	# Request modern -platform_version so Clang passes both minOS and SDK
	# version to mold. The legacy -macosx_version_min drops the SDK version.
	export LDFLAGS="-fuse-ld=mold -mlinker-version=705"
	export CMAKE_TOOLCHAIN_FILE="$2/darwin-arm64.cmake"
}

darwin_cross_info() {
	echo "target=$DARWIN_TARGET"
	echo "open-sdk=$open_sdk"
	echo "open-sdk-sha256=$open_sdk_sha"
	echo "ldflags=$LDFLAGS"
}

# verify_extract <asset.tar.zst> <dir> — fresh-extract for post-pack checks.
verify_extract() {
	rm -rf "$2"
	mkdir -p "$2"
	tar --zstd -xf "$1" -C "$2"
}

# apt_install_plan <empty-status-file> <package>... — print the packages apt
# would install for the request against an empty dpkg status. With nothing
# installed apt resolves the full closure, including packages the host already
# has, and picks one provider per virtual dependency and one alternative per
# or-group — apt-cache depends instead lists every possible solution.
apt_install_plan() {
	_apt_status=$1
	shift
	apt-get -s -o Dir::State::status="$_apt_status" \
		install -y --no-install-recommends "$@" |
		awk '/^Inst / { print $2 }' |
		LC_ALL=C sort -u
}

# apt_base_package <package> — true when the package belongs to the distro
# base system: essential/protected or priority required/important/standard.
# Every same-release ubuntu image carries these, so captured closures omit them
# instead of shipping downgrades of core system packages.
apt_base_package() {
	_apt_base_raw=$(apt-cache show "$1" 2>/dev/null) || return 1
	printf '%s\n' "$_apt_base_raw" | awk '
		/^Package:/ { stanzas++; if (stanzas > 1) exit }
		/^Essential: yes$/ || /^Protected: yes$/ || /^Priority: (required|important|standard)$/ {
			base = 1
			exit
		}
		END { exit base ? 0 : 1 }
	'
}
