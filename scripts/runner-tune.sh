#!/bin/sh
# Settings that make a disposable GitHub-hosted Linux runner faster. Anything
# else (self-hosted, a developer machine, macOS) is left untouched.
# usage: runner-tune.sh <apt|discard|writeback>...
#   apt        skip package-description translations in later apt-get updates
#   discard    stop file deletion on / waiting for TRIM
#   writeback  keep large short-lived files in memory instead of flushing them
#              while they are still being written; only for jobs with memory to
#              spare
# A setting that cannot be applied warns and never fails the job.
set -eu
[ "$#" -gt 0 ] || { echo 'usage: runner-tune.sh <apt|discard|writeback>...' >&2; exit 2; }
for setting; do
	case "$setting" in
	apt | discard | writeback) ;;
	*) echo "runner-tune: unknown setting '$setting'" >&2; exit 2 ;;
	esac
done

if [ "$(uname -s)" != Linux ] || [ "${GITHUB_ACTIONS:-}" != true ] ||
	[ "${RUNNER_ENVIRONMENT:-}" != github-hosted ]; then
	echo "runner-tune: not a GitHub-hosted Linux runner; nothing to do"
	exit 0
fi

warn() { echo "::warning::runner-tune: $1"; }

tune_apt() {
	printf 'Acquire::Languages "none";\n' |
		sudo tee /etc/apt/apt.conf.d/99-runner-tune >/dev/null || return 1
	echo "runner-tune: apt skips translations"
}

tune_discard() {
	options=$(findmnt -no OPTIONS /) || return 1
	case ",$options," in
	*,discard,*)
		sudo mount -o remount,nodiscard / || return 1
		echo "runner-tune: remounted / with nodiscard"
		;;
	*) echo "runner-tune: / is not mounted with discard" ;;
	esac
}

# Ubuntu throttles a writer once unflushed data passes about 15% of memory,
# which a parallel decompressor reaches within seconds on a runner disk.
tune_writeback() {
	for pair in dirty_background_ratio=50 dirty_ratio=80 \
		dirty_expire_centisecs=60000 dirty_writeback_centisecs=60000; do
		sudo sysctl -qw "vm.$pair" || return 1
		# sysctl exits 0 even when it ignored a refused write, so read it back.
		[ "$(sysctl -n "vm.${pair%=*}")" = "${pair#*=}" ] || return 1
		echo "runner-tune: vm.$pair"
	done
}

for setting; do
	"tune_$setting" || warn "could not apply '$setting'"
done
