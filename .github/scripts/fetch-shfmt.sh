#!/usr/bin/env bash
# Install the stable upstream Linux binary in the given tool directory.
set -euo pipefail
dest="${1:?expected a tool directory}"
case "$(uname -m)" in
x86_64) arch=amd64 ;;
aarch64) arch=arm64 ;;
*)
	echo 'Unsupported shfmt runner architecture' >&2; exit 1
	;;
esac
metadata_dir="$(mktemp -d)"
candidate=''
cleanup() {
	rm -f -- "$metadata_dir/release.json" "$metadata_dir/headers" "${candidate:-}"
	rmdir -- "$metadata_dir"
}
trap cleanup EXIT
metadata_curl=(curl)
if [[ -n "${GITHUB_TOKEN:-}" ]]; then
	# Use the shared credential transport for the API request only.
	# shellcheck source=scripts/lib/github_token.sh
	source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)/scripts/lib/github_token.sh"
	github_token_is_valid "$GITHUB_TOKEN" || {
		echo 'Invalid GitHub token format' >&2
		exit 1
	}
	metadata_curl=(github_token_curl "$GITHUB_TOKEN")
	unset GITHUB_TOKEN
fi
if http_status="$("${metadata_curl[@]}" --silent --show-error --fail --location --retry 2 \
	--dump-header "$metadata_dir/headers" --output "$metadata_dir/release.json" \
	--write-out '%{http_code}' https://api.github.com/repos/mvdan/sh/releases/latest)"; then
	release="$(cat "$metadata_dir/release.json")"
else
	status=$?
	[[ "$http_status" =~ ^[0-9]{3}$ ]] || http_status=unknown
	printf 'Release metadata request failed (curl exit %s, HTTP %s).\n' "$status" "$http_status" >&2
	if [[ -f "$metadata_dir/headers" ]]; then
		awk '{
			sub(/\r$/, "")
			if (tolower($0) ~ /^(x-ratelimit-(limit|remaining|reset|resource)|retry-after|x-github-request-id):/ &&
			    $0 ~ /^[A-Za-z0-9: _.,+-]+$/) print
		}' "$metadata_dir/headers" >&2
	fi
	exit "$status"
fi
tag="$(jq -er '.tag_name' <<<"$release")"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
asset="shfmt_${tag}_linux_${arch}"
digest="$(jq -er --arg asset "$asset" '.assets[] | select(.name == $asset) | .digest' <<<"$release")"
[[ "$digest" =~ ^sha256:[[:xdigit:]]{64}$ ]]
mkdir -p -- "$dest"
candidate="$(mktemp "$dest/.shfmt.XXXXXX")"
curl -fsSL --retry 2 "https://github.com/mvdan/sh/releases/download/$tag/$asset" >"$candidate"
printf '%s  %s\n' "${digest#sha256:}" "$candidate" | sha256sum --check --status || {
	echo "SHA-256 mismatch for $asset" >&2
	exit 1
}
chmod 0755 "$candidate"
mv -fT -- "$candidate" "$dest/shfmt"
