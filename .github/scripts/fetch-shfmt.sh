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
release="$(curl -fsSL --retry 2 https://api.github.com/repos/mvdan/sh/releases/latest)"
tag="$(jq -er '.tag_name' <<<"$release")"
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
asset="shfmt_${tag}_linux_${arch}"
digest="$(jq -er --arg asset "$asset" '.assets[] | select(.name == $asset) | .digest' <<<"$release")"
[[ "$digest" =~ ^sha256:[[:xdigit:]]{64}$ ]]
mkdir -p -- "$dest"
candidate="$(mktemp "$dest/.shfmt.XXXXXX")"
trap 'rm -f -- "$candidate"' EXIT
curl -fsSL --retry 2 "https://github.com/mvdan/sh/releases/download/$tag/$asset" >"$candidate"
printf '%s  %s\n' "${digest#sha256:}" "$candidate" | sha256sum --check --status || {
	echo "SHA-256 mismatch for $asset" >&2
	exit 1
}
chmod 0755 "$candidate"
mv -fT -- "$candidate" "$dest/shfmt"
