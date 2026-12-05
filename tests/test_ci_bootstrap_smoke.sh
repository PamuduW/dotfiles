#!/usr/bin/env bash
# Run the workflow step with synthetic process outcomes and no privilege boundary.
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
awk '
/- name: Run bootstrap as a fresh user/ { found=1; next }
found && /run: \|/ { script=1; next }
script && /^      - / { exit }
script { sub(/^          /,""); print }
' "$root/.github/workflows/validate.yml" >"$tmp/step"
[[ -s "$tmp/step" ]]
# The setup commands are inert, including the setup in the older combined step.
sudo() {
	if [[ "$*" == *'-u op'* ]]; then
		printf '  0m 02s    dotfiles install\n'
		printf '  0m 03s    dotfiles update%s\n' "$SMOKE_SUFFIX"
		return "$SMOKE_RC"
	fi
}
curl() { :; }
chmod() { :; }
export -f sudo curl chmod
for status in 33 124 0; do
	rc=0
	(cd "$tmp" && SMOKE_RC="$status" SMOKE_SUFFIX='' bash -e "$tmp/step") >/dev/null 2>&1 || rc=$?
	[[ "$rc" == "$status" ]] || {
		printf 'expected bootstrap status %d, got %d\n' "$status" "$rc" >&2; exit 1
	}
done
if (cd "$tmp" && SMOKE_RC=0 SMOKE_SUFFIX=' (some steps need attention)' bash -e "$tmp/step") >/dev/null 2>&1; then
	printf 'partial bootstrap summary was accepted\n' >&2
	exit 1
fi

# Pass the workflow's env command through to a fake bootstrap, without sudo.
cat >"$tmp/bootstrap.sh" <<'SH'
set -euo pipefail
for name in XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME XDG_RUNTIME_DIR; do
	[[ ! -v "$name" ]] || exit 27
done
printf '  0m 02s    dotfiles install\n  0m 03s    dotfiles update\n'
SH
export SMOKE_FIXTURE="$tmp"
sudo() {
	while [[ $# -gt 0 && "$1" != env ]]; do shift; done
	[[ $# -gt 0 ]] || return 1
	local -a command=("$@")
	command[${#command[@]} - 1]="$SMOKE_FIXTURE/bootstrap.sh"
	"${command[@]}"
}
export -f sudo
(cd "$tmp" && XDG_CONFIG_HOME=runner XDG_DATA_HOME=runner XDG_STATE_HOME=runner \
	XDG_CACHE_HOME=runner XDG_RUNTIME_DIR=runner bash -e "$tmp/step") >/dev/null
