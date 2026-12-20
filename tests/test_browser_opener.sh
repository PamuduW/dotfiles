#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2317  # Repository loaders and indirect test doubles.
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$TEST_DIR/.." && pwd)"
source "$TEST_DIR/lib/harness.sh"
test_harness_init
test_harness_report_init
source "$TEST_DIR/lib/dotfiles_env.sh"

# Run the installer step with only the named commands on PATH and capture logs.
browser_report() (
	local bin="$TEST_HARNESS_ROOT/browser-$BASHPID" name
	mkdir -p "$bin"
	ln -s "$(command -v grep)" "$bin/grep"
	for name in "$@"; do
		if [[ "$name" == xdg-open-wsl ]]; then
			# shellcheck disable=SC2016 # The stub's own shell expands $1.
			printf '#!/bin/sh\nopen_wsl() { explorer.exe "$1"; }\n' >"$bin/xdg-open"
			name=xdg-open
		else
			printf '#!/bin/sh\nexit 0\n' >"$bin/$name"
		fi
		chmod +x "$bin/$name"
	done
	hash -r
	PATH="$bin"
	log_skip() { printf 'SKIP %s\n' "$1"; }
	log_warn() { printf 'WARN %s\n' "$1"; }
	ensure_wslview_browser_in_bashrc
)

test_wslview_is_reported_when_present() {
	[[ "$(browser_report wslview)" == "SKIP BROWSER=wslview lives in stowed .bashrc" ]]
}

test_wsl_aware_xdg_open_is_reported_without_wslview() {
	local report
	report="$(browser_report xdg-open-wsl explorer.exe)"
	[[ "$report" == SKIP* && "$report" == *"xdg-open"* && "$report" == *"explorer.exe"* ]]
	[[ "$report" != *"BROWSER=wslview lives"* ]]
}

test_missing_opener_warns_without_failing() {
	local report
	report="$(browser_report xdg-open)"
	[[ "$report" == WARN* && "$report" == *"BROWSER"* ]]
	report="$(browser_report)"
	[[ "$report" == WARN* ]]
}

expect_success 'wslview is reported when it is installed' test_wslview_is_reported_when_present
expect_success 'a WSL-aware xdg-open is reported when wslview is missing' test_wsl_aware_xdg_open_is_reported_without_wslview
expect_success 'a missing URL opener warns without failing installation' test_missing_opener_warns_without_failing

test_harness_cleanup
finish_tests
