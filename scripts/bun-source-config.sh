#!/bin/sh
# shellcheck disable=SC2034 # Variables form the public API for callers.
# Sourceable, side-effect-free configuration shared by resolver/build/tests.
bun_source_rust_channel() {
	channel=$(sed -nE 's/^[[:space:]]*channel[[:space:]]*=[[:space:]]*"([^"]+)"[[:space:]]*(#.*)?$/\1/p' "$1") || return 1
	case "$channel" in
	nightly-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) printf '%s\n' "$channel" ;;
	*) return 1 ;;
	esac
}

bun_source_config() {
	bun_version=$1
	bun_commit=${2:-}
	bun_remove=${3:-aot,lint,fmt}
	if ! printf '%s\n' "$bun_version" | grep -Eq '^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'; then
		echo 'Bun source version must be a numeric major.minor.patch release version' >&2; return 1
	fi
	case "$bun_remove" in ,* | *, | *,,*)
		echo 'BUN_REMOVE must be a comma-separated subset of aot,lint,fmt,bundler (or none)' >&2; return 1 ;;
	esac
	bun_profile=
	if [ "$bun_remove" != none ]; then
		old_ifs=$IFS; IFS=,
		for feature in $bun_remove; do
			case "$feature" in aot | lint | fmt | bundler) ;; *)
				IFS=$old_ifs
				echo "Unsupported Bun removal: $feature. SQLite and package management must remain enabled." >&2
				return 1 ;;
			esac
		done
		IFS=$old_ifs
		for feature in aot lint fmt bundler; do
			case ",$bun_remove," in *",$feature,"*) bun_profile="${bun_profile:+$bun_profile-}$feature" ;; esac
		done
	fi
	bun_profile=${bun_profile:-none}
	bun_remove=$(printf '%s' "$bun_profile" | tr '-' ',')
	if [ -n "$bun_commit" ]; then
		case "$bun_commit" in *[!a-f0-9]*) echo 'Development source must be a full lowercase commit SHA' >&2; return 1 ;; esac
		[ "${#bun_commit}" -eq 40 ] || { echo 'Development source must be a full commit SHA' >&2; return 1; }
		bun_canary=on
		bun_ref=$bun_commit
		bun_identity="dev-$bun_commit"
	else
		bun_canary=off
		bun_ref="bun-v$bun_version"
		bun_identity="v$bun_version"
	fi
	# The standard build is what consumers install: bun/v<version>, named like
	# every other product. Development commits and other removal profiles stay
	# under bun-custom/ so they can never replace it.
	if [ -z "$bun_commit" ] && [ "$bun_profile" = aot-lint-fmt ]; then
		bun_release_tag="bun/v$bun_version"
		bun_asset_version=$bun_version
	else
		bun_release_tag="bun-custom/$bun_identity-$bun_profile-r3"
		bun_asset_version="$bun_identity-$bun_profile-r3"
	fi
}
