#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2030,SC2031  # Each test sets its own fixture.
# keep-awake with a fake powershell.exe, and its link, which only WSL gets.
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$TEST_DIR/.." && pwd)"
source "$TEST_DIR/lib/harness.sh"
test_harness_init
PATH="$ORIGINAL_PATH"
export PATH
test_harness_report_init
source "$REPO_DIR/scripts/lib/installers/stow.sh"
source "$REPO_DIR/scripts/lib/components/registry.sh"
source "$REPO_DIR/scripts/lib/components/probes.sh"
log_step() { printf '%s\n' "$*"; }
log_ok() { :; }

command="$REPO_DIR/bin/bin/keep-awake"
windows="$TEST_HARNESS_ROOT/windows"
mkdir -p "$windows"
cat >"$windows/powershell.exe" <<'SH'
#!/bin/sh
printf '%s\n' "KA_INTERVAL=$KA_INTERVAL" "WSLENV=$WSLENV" "$@"
SH
chmod +x "$windows/powershell.exe"

test_interval_reaches_windows() (
	local output
	output="$(WSLENV=OTHER/p PATH="$windows:$PATH" "$command" 5)" || return 1
	[[ "$output" == $'KA_INTERVAL=5\nWSLENV=OTHER/p:KA_INTERVAL\n-NoProfile\n-NonInteractive\n-Command\n'* ]] || return 1
	# PowerShell 5.1 reads 0x80000003 as a negative number, and its own
	# variables must arrive unexpanded.
	# shellcheck disable=SC2016
	[[ "$output" == *'[uint32]2147483651'*'$env:KA_INTERVAL'* && "$output" != *'uint32]0x'* ]] || return 1
	output="$(env -u WSLENV PATH="$windows:$PATH" "$command")" || return 1
	[[ "$output" == $'KA_INTERVAL=60\nWSLENV=KA_INTERVAL\n'* ]]
)

test_bad_interval_is_refused() (
	local value output rc
	for value in abc 0 -1 1.5 08; do
		rc=0
		output="$(PATH="$windows:$PATH" "$command" "$value" 2>&1)" || rc=$?
		[[ "$rc" -eq 2 && "$output" == 'usage: keep-awake [seconds]' ]] || return 1
	done
)

test_missing_interop_is_explained() (
	local output rc=0
	mkdir -p "$TEST_HARNESS_ROOT/no-windows"
	ln -s "$(type -P bash)" "$TEST_HARNESS_ROOT/no-windows/bash"
	output="$(PATH="$TEST_HARNESS_ROOT/no-windows" "$command" 2>&1)" || rc=$?
	[[ "$rc" -eq 1 && "$output" == *'powershell.exe'*'interop'* ]]
)

# A hand-made copy is backed up, and a second run changes nothing.
test_wsl_links_it_once() (
	command -v stow >/dev/null || return 0
	COMP_PLATFORM=wsl
	export HOME="$TEST_HARNESS_ROOT/wsl-home"
	local output backup
	mkdir -p "$HOME/bin"
	printf 'made by hand\n' >"$HOME/bin/keep-awake"
	output="$(DOTFILES_DIR="$REPO_DIR" stow_dotfiles)" || return 1
	backup="$(sed -n 's/.*Back up existing dotfiles to: //p' <<<"$output")"
	[[ "$(<"$backup/bin/keep-awake")" == 'made by hand' ]] || return 1
	rm -r -- "$backup"
	[[ "$(readlink -f "$HOME/bin/keep-awake")" == "$command" ]] || return 1
	output="$(DOTFILES_DIR="$REPO_DIR" stow_dotfiles)" || return 1
	[[ "$output" != *'Back up'* && "$(_comp_probe_dotfiles)" == installed\|* ]] || return 1
	rm -- "$HOME/bin/keep-awake"
	[[ "$(_comp_probe_dotfiles)" == 'missing|1 '* ]]
)

test_other_systems_do_not_get_it() (
	command -v stow >/dev/null || return 0
	for COMP_PLATFORM in linux macos; do
		export HOME="$TEST_HARNESS_ROOT/$COMP_PLATFORM-home"
		mkdir -p "$HOME"
		DOTFILES_DIR="$REPO_DIR" stow_dotfiles >/dev/null || return 1
		DOTFILES_DIR="$REPO_DIR" stow_packages --restow || return 1
		[[ -L "$HOME/bin/ex" && ! -e "$HOME/bin/keep-awake" ]] || return 1
		[[ "$(_comp_probe_dotfiles)" == installed\|* ]] || return 1
	done
)

test_restow_uses_the_same_rule() (
	grep -Fq 'stow_packages --restow' "$REPO_DIR/bin/bin/dotfiles"
)

expect_success 'the interval and the script reach Windows PowerShell' test_interval_reaches_windows
expect_success 'an interval that is not a positive whole number is refused' test_bad_interval_is_refused
expect_success 'a WSL without Windows programs gets an explanation' test_missing_interop_is_explained
expect_success 'WSL gets the link once and keeps a copy made by hand' test_wsl_links_it_once
expect_success 'Linux and macOS do not get the command' test_other_systems_do_not_get_it
expect_success 'restow links the same commands' test_restow_uses_the_same_rule

test_harness_cleanup
finish_tests
