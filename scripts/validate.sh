#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$SCRIPT_DIR/.." && pwd)"
mode="${1:-check}"

mapfile -t shell_files < <(find "$REPO_DIR" \
	-path "$REPO_DIR/.git" -prune -o \
	-path "$REPO_DIR/log" -prune -o \
	-type f \( -name '*.sh' -o -path "$REPO_DIR/bash/.bashrc" -o -path "$REPO_DIR/bash/.bash_aliases" \
	-o -path "$REPO_DIR/bin/bin/*" -o -path "$REPO_DIR/install.sh" \) -print | sort)
mapfile -t json_files < <(find "$REPO_DIR" \
	-path "$REPO_DIR/.git" -prune -o \
	-path "$REPO_DIR/log" -prune -o \
	-type f -name '*.json' -print | sort)
production_files=()
test_files=()
for shell_file in "${shell_files[@]}"; do
	if [[ "$shell_file" == "$REPO_DIR/tests/"* ]]; then
		test_files+=("$shell_file")
	else
		production_files+=("$shell_file")
	fi
done

version="$(shfmt --version 2>/dev/null || true)"
if [[ ! "$version" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
	[[ "$(printf '%s\n' 3.15.0 "${version#v}" | sort -V | head -n1)" != 3.15.0 ]]; then
	printf 'Validation requires stable shfmt 3.15.0 or newer (found %s). See docs/development.md.\n' "${version:-none}" >&2
	exit 1
fi

case "$mode" in
--format)
	shfmt -w "${shell_files[@]}"
	;;
check | '') ;;
*)
	echo "Usage: scripts/validate.sh [--format]" >&2
	exit 2
	;;
esac

printf 'Checking Bash syntax...\n'
for shell_file in "${shell_files[@]}"; do
	bash -n "$shell_file"
done

if command -v shellcheck >/dev/null 2>&1; then
	printf 'Running ShellCheck on production code...\n'
	# Bash namerefs to associative arrays trigger SC2178/SC2313 false positives.
	# SC2034 stays enabled so new dead variables are caught; files that publish
	# cross-module globals carry a local disable with a reason.
	shellcheck -x -e SC1091,SC2178,SC2313 "${production_files[@]}"
	printf 'Running ShellCheck warning checks on test harnesses...\n'
	# Test namerefs and source-time metadata arrays produce known false positives.
	shellcheck -x -S warning -e SC1091,SC2034,SC2178,SC2313 "${test_files[@]}"
else
	printf 'ShellCheck not installed; skipping static analysis.\n' >&2
fi

printf 'Checking shell formatting with shfmt %s...\n' "$version"
shfmt -d "${shell_files[@]}"

if ((${#json_files[@]} > 0)); then
	if command -v jq >/dev/null 2>&1; then
		printf 'Checking JSON syntax...\n'
		jq empty "${json_files[@]}"
	else
		printf 'jq not installed; skipping JSON syntax checks.\n' >&2
	fi
fi

if command -v zizmor >/dev/null 2>&1; then
	printf 'Checking workflow security...\n'
	zizmor --offline --quiet "$REPO_DIR/.github/workflows"
else
	printf 'zizmor not installed; skipping workflow security check.\n' >&2
fi

printf 'Checking the shared contract...\n'
"$REPO_DIR/tests/check_shared_contract.sh"

printf 'Checking diff whitespace...\n'
git -C "$REPO_DIR" diff --check

"$REPO_DIR/tests/run.sh"
