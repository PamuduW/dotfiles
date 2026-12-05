#!/usr/bin/env bash
set -euo pipefail

tests="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/tests" "$tmp/caller/.local/bin"
cp "$tests/run.sh" "$tmp/tests/"
touch "$tmp/caller/.local/bin/lazygit"
cat >"$tmp/tests/test_home.sh" <<'FIXTURE'
#!/usr/bin/env bash
set -eu
[[ "$HOME" != "$CALLER" && ! -e "$HOME/.local/bin/lazygit" ]]
for dir in "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR"; do
	[[ "$dir" == "$HOME/"* && -d "$dir" ]]
done
FIXTURE
CALLER="$tmp/caller" HOME="$tmp/caller" XDG_CONFIG_HOME="$tmp/caller/config" \
	XDG_DATA_HOME="$tmp/caller/data" XDG_STATE_HOME="$tmp/caller/state" \
	XDG_CACHE_HOME="$tmp/caller/cache" XDG_RUNTIME_DIR="$tmp/caller/run" bash "$tmp/tests/run.sh"
