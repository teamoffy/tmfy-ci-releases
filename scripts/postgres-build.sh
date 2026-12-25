#!/bin/sh
# Build PostgreSQL + timescaledb + pgvector + VectorChord into a tar.zst rooted
# at opt/postgresql. Smoke test is a live throwaway cluster. Linux only.
# usage: postgres-build.sh <pg-version> <timescale-version> <pgvector-version> <vchord-version|none>
#   e.g. postgres-build.sh 18.7 2.32.3 1.0.0 1.5.0
# env:
#   POSTGRES_PLATFORM  asset platform suffix, e.g. linux-x64 (required)
#   POSTGRES_WORK      work dir (default .postgres-work)
#   Optional expected sha256 checks:
#     POSTGRES_UPSTREAM_SHA256, TIMESCALEDB_UPSTREAM_SHA256,
#     PGVECTOR_UPSTREAM_SHA256
#   VCHORD_UPSTREAM_SHA256 overrides the release's .zip.sha256 sidecar.
set -eu
pg_version="${1:?usage: postgres-build.sh <pg> <timescale> <pgvector> <vchord|none>}"
ts_version="${2:?usage: postgres-build.sh <pg> <timescale> <pgvector> <vchord|none>}"
vec_version="${3:?usage: postgres-build.sh <pg> <timescale> <pgvector> <vchord|none>}"
vchord_version="${4:?usage: postgres-build.sh <pg> <timescale> <pgvector> <vchord|none>}"
platform="${POSTGRES_PLATFORM:?POSTGRES_PLATFORM must be set (e.g. linux-x64)}"
work="${POSTGRES_WORK:-$PWD/.postgres-work}"
out="$work/out"
prefix="$work/stage/opt/postgresql"

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=/dev/null
. "$script_dir/lib.sh"
require_native_platform postgres-build.sh "$platform"
setup_cpu_baseline "$platform"
require_linux postgres-build.sh "VectorChord ships Linux binaries only, and the asset targets Linux runners"
rm -rf "$work"
mkdir -p "$prefix" "$out" "$work/src/postgresql" "$work/src/timescaledb" "$work/src/pgvector"

# ---------------------------------------------------------------- dependencies
# --no-upgrade avoids re-downloading newer builds of packages the runner image
# already has; on a degraded mirror those upgrades can dominate the job.
apt_update -o Acquire::Retries=3
sudo apt-get -o Acquire::Retries=3 install -y --no-install-recommends --no-upgrade \
	bison build-essential cmake flex libicu-dev libreadline-dev libssl-dev \
	pkg-config unzip zlib1g-dev zstd
setup_linux_toolchain

UPSTREAM_SHA_LOG="$work/upstream-sha256s.txt"
: >"$UPSTREAM_SHA_LOG"

# ------------------------------------------------------------------ postgresql
fetch "https://ftp.postgresql.org/pub/source/v${pg_version}/postgresql-${pg_version}.tar.gz" \
	"$work/postgresql.tar.gz" "${POSTGRES_UPSTREAM_SHA256:-}"
tar -xzf "$work/postgresql.tar.gz" -C "$work/src/postgresql" --strip-components=1
(
	cd "$work/src/postgresql"
	./configure --prefix="$prefix" --with-icu --with-openssl
	make -s -j "$(ncpu)"
	make -s install
	make -s -C contrib/pgcrypto install
	make -s -C contrib/pg_stat_statements install
)

# ------------------------------------------------------------------ timescaledb
fetch "https://github.com/timescale/timescaledb/archive/refs/tags/${ts_version}.tar.gz" \
	"$work/timescaledb.tar.gz" "${TIMESCALEDB_UPSTREAM_SHA256:-}"
tar -xzf "$work/timescaledb.tar.gz" -C "$work/src/timescaledb" --strip-components=1
(
	cd "$work/src/timescaledb"
	PATH="$prefix/bin:$PATH" ./bootstrap -DREGRESS_CHECKS=OFF -DWARNINGS_AS_ERRORS=OFF
	make -s -C build -j "$(ncpu)"
	make -s -C build install
)

# --------------------------------------------------------------------- pgvector
fetch "https://github.com/pgvector/pgvector/archive/refs/tags/v${vec_version}.tar.gz" \
	"$work/pgvector.tar.gz" "${PGVECTOR_UPSTREAM_SHA256:-}"
tar -xzf "$work/pgvector.tar.gz" -C "$work/src/pgvector" --strip-components=1
make -s -C "$work/src/pgvector" -j "$(ncpu)" PG_CONFIG="$prefix/bin/pg_config" OPTFLAGS="$CPU_BASELINE_FLAGS"
make -s -C "$work/src/pgvector" install PG_CONFIG="$prefix/bin/pg_config" OPTFLAGS="$CPU_BASELINE_FLAGS"

# -------------------------------------------------------------------- vchord
# PGSTY publishes prebuilt .zip archives keyed to the PG major. Pass `none` as
# the vchord arg to skip it.
pg_major=${pg_version%%.*}
vchord_preload=timescaledb
vchord_exts=""
if [ "$vchord_version" != none ]; then
	case "$(dpkg --print-architecture)" in
	amd64) vchord_arch=x86_64 ;;
	arm64) vchord_arch=aarch64 ;;
	*) echo "postgres-build.sh: unsupported dpkg arch $(dpkg --print-architecture)" >&2; exit 1 ;;
	esac
	vchord_zip="postgresql-${pg_major}-vchord_${vchord_version}_${vchord_arch}-linux-gnu.zip"
	vchord_url="https://github.com/pgsty/vchord/releases/download/${vchord_version}/${vchord_zip}"
	# Prefer the caller's pin; otherwise verify against the release sidecar.
	vchord_sha="${VCHORD_UPSTREAM_SHA256:-}"
	if [ -z "$vchord_sha" ]; then
		curl -fsSL --retry 3 -o "$work/${vchord_zip}.sha256" "${vchord_url}.sha256"
		vchord_sha=$(awk 'NR == 1 { print $1 }' "$work/${vchord_zip}.sha256")
		[ -n "$vchord_sha" ] || {
			echo "postgres-build.sh: missing checksum in ${vchord_zip}.sha256" >&2
			exit 1
		}
	fi
	fetch "$vchord_url" "$work/${vchord_zip}" "$vchord_sha"
	unzip -q "$work/${vchord_zip}" -d "$work/vchord"
	cp -a "$work/vchord/pkglibdir/." "$prefix/lib/"
	cp -a "$work/vchord/sharedir/extension/." "$prefix/share/extension/"
	mkdir -p "$prefix/share/licenses/vchord"
	cp -a "$work/vchord/LICENSE" "$prefix/share/licenses/vchord/LICENSE"
	vchord_preload=timescaledb,vchord
	vchord_exts="CREATE EXTENSION IF NOT EXISTS vchord;"
fi

# -------------------------------------------------------------- smoke: live DB
data="$work/pgdata"
"$prefix/bin/initdb" -D "$data" --auth-host=trust --auth-local=trust --username=postgres
"$prefix/bin/pg_ctl" -D "$data" -l "$work/pg.log" \
	-o "-p 55432 -c fsync=off -c synchronous_commit=off -c full_page_writes=off -c autovacuum=off -c shared_preload_libraries=pg_stat_statements,${vchord_preload}" \
	start
"$prefix/bin/pg_isready" -h 127.0.0.1 -p 55432
"$prefix/bin/psql" -h 127.0.0.1 -p 55432 -U postgres -d postgres -v ON_ERROR_STOP=1 \
	-c "CREATE EXTENSION IF NOT EXISTS pgcrypto; CREATE EXTENSION IF NOT EXISTS pg_stat_statements; CREATE EXTENSION IF NOT EXISTS timescaledb; CREATE EXTENSION IF NOT EXISTS vector; $vchord_exts"
"$prefix/bin/psql" -h 127.0.0.1 -p 55432 -U postgres -d postgres -v ON_ERROR_STOP=1 \
	-c "SELECT count(*) FROM pg_stat_statements"
extension_list=$("$prefix/bin/psql" -h 127.0.0.1 -p 55432 -U postgres -d postgres -Atc \
	"SELECT extname || '=' || extversion FROM pg_extension ORDER BY 1")
echo "$extension_list"
for want in pgcrypto pg_stat_statements timescaledb vector; do
	echo "$extension_list" | grep -q "^${want}=" || {
		echo "postgres-build.sh: extension ${want} missing after CREATE" >&2
		"$prefix/bin/pg_ctl" -D "$data" stop -m fast || true
		exit 1
	}
done
if [ "$vchord_version" != none ]; then
	echo "$extension_list" | grep -q '^vchord=' || {
		echo "postgres-build.sh: extension vchord missing after CREATE" >&2
		"$prefix/bin/pg_ctl" -D "$data" stop -m fast || true
		exit 1
	}
fi
"$prefix/bin/pg_ctl" -D "$data" stop -m fast

# -------------------------------------------------------------------- package
{
	echo "product=postgres"
	echo "version=${pg_version}-timescale${ts_version}-pgvector${vec_version}-vchord${vchord_version}"
	echo "platform=$platform"
	echo "cpu-baseline=$CPU_BASELINE"
	echo "linker=$("$MOLD_LINKER" --version)"
	echo "cflags=$CFLAGS"
	echo "cxxflags=$CXXFLAGS"
	echo "configure=--with-icu --with-openssl (plus contrib/pgcrypto, contrib/pg_stat_statements)"
	echo "timescaledb-bootstrap=-DREGRESS_CHECKS=OFF -DWARNINGS_AS_ERRORS=OFF"
	echo "pgvector-optflags=$CPU_BASELINE_FLAGS (runtime CPU dispatch enabled)"
	if [ "$vchord_version" != none ]; then
		echo "vchord-source=https://github.com/pgsty/vchord/releases/tag/${vchord_version} (AGPL-3.0-only; LICENSE at share/licenses/vchord/LICENSE)"
	fi
	echo "cc=$(${CC:-cc} --version | head -n 1)"
	echo "upstream-checksums:"
	cat "$UPSTREAM_SHA_LOG"
	true
} >"$prefix/BUILD-INFO.txt"

asset="$out/postgres-${pg_version}-timescale${ts_version}-pgvector${vec_version}-vchord${vchord_version}-${platform}.tar.zst"
# Tied to 26.04: the server links that release's system ICU and OpenSSL.
GLIBC_FLOOR=2.43 sh "$script_dir/pack.sh" "$work/stage" "$asset" opt

# Re-extract the archive and re-check the layout.
verify="$work/verify"
verify_extract "$asset" "$verify"
[ -f "$verify/opt/postgresql/BUILD-INFO.txt" ] || {
	echo "postgres-build.sh: packaged archive is missing BUILD-INFO.txt" >&2
	exit 1
}
[ -x "$verify/opt/postgresql/bin/postgres" ] || {
	echo "postgres-build.sh: packaged archive is missing bin/postgres" >&2
	exit 1
}
[ -f "$verify/opt/postgresql/share/extension/timescaledb.control" ] || {
	echo "postgres-build.sh: packaged archive is missing timescaledb extension files" >&2
	exit 1
}
[ -f "$verify/opt/postgresql/lib/pg_stat_statements.so" ] &&
	[ -f "$verify/opt/postgresql/share/extension/pg_stat_statements.control" ] || {
	echo "postgres-build.sh: packaged archive is missing pg_stat_statements extension files" >&2
	exit 1
}
if [ "$vchord_version" != none ]; then
	[ -f "$verify/opt/postgresql/lib/vchord.so" ] &&
		[ -f "$verify/opt/postgresql/share/extension/vchord.control" ] &&
		[ -f "$verify/opt/postgresql/share/licenses/vchord/LICENSE" ] || {
		echo "postgres-build.sh: packaged archive is missing vchord library, control file, or license" >&2
		exit 1
	}
fi
echo "built $asset"
