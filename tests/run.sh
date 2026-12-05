#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
failed=0
suite_root="$(mktemp -d)"
trap 'rm -rf -- "$suite_root"' EXIT
# Manager or Git overrides inherited from an interactive shell bypass HOME.
unset GIT_CONFIG_GLOBAL NVM_DIR ASDF_DIR ASDF_DATA_DIR CODEX_HOME

# This runs the test files only. scripts/validate.sh is the full gate (syntax,
# ShellCheck, shfmt, JSON, whitespace, then this runner) and is what CI calls.
printf 'Running test files only. For the full gate run: scripts/validate.sh\n'

while IFS= read -r test_file; do
	printf '\n== %s ==\n' "$(basename "$test_file")"
	name="${test_file##*/}"
	export HOME="$suite_root/${name%.sh}"
	export XDG_CONFIG_HOME="$HOME/.config" XDG_DATA_HOME="$HOME/.local/share"
	export XDG_STATE_HOME="$HOME/.local/state" XDG_CACHE_HOME="$HOME/.cache" XDG_RUNTIME_DIR="$HOME/run"
	mkdir -p -- "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME" "$XDG_RUNTIME_DIR"
	if ! bash "$test_file"; then
		failed=$((failed + 1))
	fi
done < <(find "$TEST_DIR" -maxdepth 1 -type f \( -name 'test_*.sh' -o -name 'regression_paths.sh' \) -print | sort)

if ((failed > 0)); then
	printf '\n%d test file(s) failed.\n' "$failed" >&2
	exit 1
fi
printf '\nAll test files passed.\n'
