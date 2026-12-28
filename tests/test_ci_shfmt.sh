#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
printf 'fixture formatter\n' >"$tmp/binary"
# A controlled Releases API and asset host. Verification uses the real sha256sum.
curl() {
	local headers='' output='' write_out='' config='' url="${*: -1}"
	[[ -z "${GITHUB_TOKEN:-}" ]] || return 92
	while (($#)); do
		case "$1" in
		--config)
			[[ "$2" == - ]] || return 92
			IFS= read -r config || return 92
			shift
			;;
		--dump-header)
			headers="$2"; shift
			;;
		--output)
			output="$2"; shift
			;;
		--write-out)
			write_out="$2"; shift
			;;
		esac
		shift
	done
	case "$url" in
	https://api.github.com/repos/mvdan/sh/releases/latest)
		if [[ "$STATE" == authenticated ]]; then
			[[ "$config" == 'header = "Authorization: Bearer fixture_token_for_release_metadata"' ]] || return 92
		else
			[[ -z "$config" ]] || return 92
		fi
		if [[ "$STATE" == metadata403 ]]; then
			[[ -z "$headers" ]] || printf 'HTTP/2 403\r\nx-ratelimit-remaining: 5\r\nAuthorization: DO_NOT_PRINT_HEADER\r\n' >"$headers"
			[[ -z "$write_out" ]] || printf 403
			return 22
		fi
		local payload
		case "$STATE" in
		malformed) payload='not json' ;;
		missing_digest) payload='{"tag_name":"v3.15.1","assets":[]}' ;;
		*) payload="$(printf '{"tag_name":"v3.15.1","assets":[{"name":"shfmt_v3.15.1_linux_amd64","digest":"sha256:%s"}]}' "$DIGEST")" ;;
		esac
		if [[ -n "$output" ]]; then
			printf '%s' "$payload" >"$output"
		else
			printf '%s' "$payload"
		fi
		[[ -z "$write_out" ]] || printf 200
		;;
	https://github.com/mvdan/sh/releases/download/v3.15.1/shfmt_v3.15.1_linux_amd64)
		[[ -z "$config" ]] || return 92
		cat "$FIXTURE_BINARY"
		[[ "$STATE" != partial ]] || return 18
		;;
	*) return 91 ;;
	esac
}
uname() { echo x86_64; }
export -f curl uname
export FIXTURE_BINARY="$tmp/binary"
for state in mismatch verified authenticated metadata403 malformed missing_digest partial; do
	dest="$tmp/$state"
	mkdir -p "$dest"
	printf 'previous formatter\n' >"$dest/shfmt"
	digest="$(sha256sum "$tmp/binary" | cut -d' ' -f1)"
	[[ "$state" != mismatch ]] || digest="$(printf '%064d' 0)"
	rc=0
	token=''
	[[ "$state" != authenticated ]] || token=fixture_token_for_release_metadata
	STATE="$state" DIGEST="$digest" GITHUB_TOKEN="$token" bash "$root/.github/scripts/fetch-shfmt.sh" "$dest" >"$tmp/output" 2>&1 || rc=$?
	if [[ "$state" == verified || "$state" == authenticated ]]; then
		[[ "$rc" == 0 && -x "$dest/shfmt" ]] && cmp "$tmp/binary" "$dest/shfmt" || exit 1
	else
		[[ "$rc" != 0 && "$(cat "$dest/shfmt")" == 'previous formatter' ]] || exit 1
	fi
	! grep -q 'fixture_token_for_release_metadata' "$tmp/output" || exit 1
	if [[ "$state" == metadata403 ]]; then
		grep -q 'HTTP 403' "$tmp/output" || {
			cat "$tmp/output"; exit 1
		}
		grep -q 'x-ratelimit-remaining: 5' "$tmp/output" || exit 1
		! grep -q 'DO_NOT_PRINT_HEADER' "$tmp/output" || exit 1
	fi
	[[ -z "$(find "$dest" -name '.shfmt.*' -print)" ]] || exit 1
done
