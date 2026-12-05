#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
printf 'fixture formatter\n' >"$tmp/binary"
# A controlled Releases API and asset host. Verification uses the real sha256sum.
curl() {
	case "${*: -1}" in
	https://api.github.com/repos/mvdan/sh/releases/latest)
		printf '{"tag_name":"v3.15.1","assets":[{"name":"shfmt_v3.15.1_linux_amd64","digest":"sha256:%s"}]}' "$DIGEST"
		;;
	https://github.com/mvdan/sh/releases/download/v3.15.1/shfmt_v3.15.1_linux_amd64) cat "$FIXTURE_BINARY" ;;
	*) return 91 ;;
	esac
}
uname() { echo x86_64; }
export -f curl uname
export FIXTURE_BINARY="$tmp/binary"
for state in mismatch verified; do
	digest="$(sha256sum "$tmp/binary" | cut -d' ' -f1)"
	[[ "$state" == verified ]] || digest="$(printf '%064d' 0)"
	rc=0
	DIGEST="$digest" bash "$root/.github/scripts/fetch-shfmt.sh" "$tmp/bin" >/dev/null 2>&1 || rc=$?
	if [[ "$state" == verified ]]; then
		[[ "$rc" == 0 && -x "$tmp/bin/shfmt" ]] && cmp "$tmp/binary" "$tmp/bin/shfmt" || exit 1
	else
		[[ "$rc" != 0 && ! -e "$tmp/bin/shfmt" ]] || exit 1
	fi
done
