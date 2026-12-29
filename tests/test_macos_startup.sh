#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091,SC2016,SC2317  # Loader paths, child-shell code and test doubles.
# Startup on a simulated Mac: a stubbed uname and a fixture Homebrew prefix.
#
# This proves which route is taken and that nothing is written on a refusal. It
# is not evidence that any of it runs on a Mac.
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$TEST_DIR/.." && pwd)"
# shellcheck source=tests/lib/harness.sh
source "$TEST_DIR/lib/harness.sh"
test_harness_init
PATH="$ORIGINAL_PATH"
export PATH
test_harness_report_init
# shellcheck source=tests/lib/macos.sh
source "$TEST_DIR/lib/macos.sh"
SESSION_LIB="$DOTFILES_SHARED_ROOT/scripts/lib/shared/macos_session.sh"

# --- the session both products enter -----------------------------------------

test_session_is_inert_off_macos() (
	source "$SESSION_LIB"
	local before="$PATH"
	uname() { echo Linux; }
	macos_session_enter /nonexistent/script --flag && [[ "$PATH" == "$before" ]]
)

test_session_puts_gnu_tools_first_once() (
	make_mac session
	[[ "$(on_mac bash -c '
		set -euo pipefail
		source "$1"
		macos_session_enter "$1"
		once="$PATH"
		macos_session_enter "$1"
		[[ "$PATH" == "$once" ]]
		fixture-gnu
		command -v python3
	' _ "$SESSION_LIB")" == "gnu"$'\n'"$MAC/brew/bin/python3" ]]
)

test_session_names_every_missing_formula() (
	make_mac incomplete
	rm -- "$MAC/brew/bin/flock" "$MAC/brew/bin/python3"
	rm -r -- "$MAC/brew/opt/grep"
	local output
	! output="$(on_mac bash -c 'source "$1"; macos_session_enter "$1"' _ "$SESSION_LIB" 2>&1)" || return 1
	[[ "$output" == *"$MAC/brew/bin/brew install flock grep python3"* ]]
)

test_session_without_homebrew_names_the_installer() (
	make_mac no-brew
	rm -r -- "$MAC/brew"
	local output
	# The real default prefix must not rescue this fixture on an actual Mac.
	! output="$(on_mac bash -c 'source "$1"; _MACOS_DEFAULT_PREFIX=/nonexistent; macos_session_enter "$1"' \
		_ "$SESSION_LIB" 2>&1)" || return 1
	[[ "$output" == *'https://brew.sh'* && "$output" == *'bash coreutils flock git grep python3'* ]]
)

test_session_refuses_rosetta() (
	make_mac rosetta x86_64 1
	local output
	! output="$(on_mac bash -c 'source "$1"; macos_session_enter "$1"' _ "$SESSION_LIB" 2>&1)" || return 1
	[[ "$output" == *Rosetta* ]]
)

# An old Bash is simulated, because CI has no 3.2 to start from.
test_session_restarts_an_old_bash_once() (
	make_mac old-bash
	cat >"$MAC/launcher with space" <<'SH'
set -euo pipefail
source "$SESSION_LIB"
[[ -n "${_MACOS_SESSION_RESTARTED:-}" && "${STILL_OLD:-0}" == 0 ]] || _macos_session_bash_is_old() { return 0; }
macos_session_enter "${BASH_SOURCE[0]}" "$@"
printf '<%s>' "${0##*/}" "$@"
printf ' marker=%s' "${_MACOS_SESSION_RESTARTED:-none}"
SH
	local output
	output="$(on_mac SESSION_LIB="$SESSION_LIB" bash "$MAC/launcher with space" 'a b' --flag)" || return 1
	[[ "$output" == '<launcher with space><a b><--flag> marker=none' ]] || return 1
	! output="$(on_mac SESSION_LIB="$SESSION_LIB" STILL_OLD=1 bash "$MAC/launcher with space" 2>&1)" || return 1
	[[ "$output" == *'still older than 5'* ]]
)

# --- bootstrap ----------------------------------------------------------------

# make_remotes: logging stand-ins for the three repositories.
make_remotes() {
	local name work
	mkdir -p -- "$MAC/remotes"
	for name in dotfiles agentbot dotfiles-shared; do
		work="$MAC/work-$name"
		mkdir -p -- "$work/bin/bin" "$work/scripts/lib/shared/tui"
		printf '#!/usr/bin/env bash\nprintf "%s %%s\\n" "$*" >>"$BOOTSTRAP_TEST_LOG"\n' "$name-install" >"$work/install.sh"
		printf '#!/usr/bin/env bash\nprintf "%s %%s\\n" "$*" >>"$BOOTSTRAP_TEST_LOG"\n' "$name-cli" >"$work/bin/bin/dotfiles"
		printf '#!/usr/bin/env bash\nprintf "%s %%s\\n" "$*" >>"$BOOTSTRAP_TEST_LOG"\n[[ "$1 $2" != "memory status" ]] || exit 2\n' \
			"$name-cli" >"$work/bin/agentbot"
		cp -- "$ROOT/bootstrap.sh" "$work/bootstrap.sh"
		cp -- "$DOTFILES_SHARED_ROOT/scripts/lib/shared/github_token.sh" "$work/scripts/lib/shared/"
		chmod +x -- "$work/install.sh" "$work/bin/bin/dotfiles" "$work/bin/agentbot"
		"$REAL_GIT" init -q -b main "$work"
		"$REAL_GIT" -C "$work" -c user.name=t -c user.email=t@example.invalid add -A
		"$REAL_GIT" -C "$work" -c user.name=t -c user.email=t@example.invalid commit -q -m fixture
		"$REAL_GIT" clone -q --bare "$work" "$MAC/remotes/$name.git"
	done
	printf '#!/bin/sh\nexit 0\n' >"$MAC/brew/bin/node"
	cp -- "$MAC/brew/bin/node" "$MAC/brew/bin/npx"
	chmod +x -- "$MAC/brew/bin/node" "$MAC/brew/bin/npx"
}

mac_bootstrap() {
	on_mac BOOTSTRAP_TEST_LOG="$MAC/calls.log" BOOTSTRAP_ANSWERS='' \
		BOOTSTRAP_DOTFILES_URL="$MAC/remotes/dotfiles.git" \
		BOOTSTRAP_AGENTBOT_URL="$MAC/remotes/agentbot.git" \
		BOOTSTRAP_SHARED_URL="$MAC/remotes/dotfiles-shared.git" "$@"
}

test_bootstrap_stops_before_writing_when_unprepared() (
	make_mac unprepared
	rm -- "$MAC/brew/bin/bash" "$MAC/brew/bin/git"
	local output way
	for way in file pipe; do
		if [[ "$way" == file ]]; then
			! output="$(mac_bootstrap BOOTSTRAP_SELECTION=1 bash "$ROOT/bootstrap.sh" </dev/null 2>&1)" || return 1
		else
			! output="$(mac_bootstrap BOOTSTRAP_SELECTION=1 bash <"$ROOT/bootstrap.sh" 2>&1)" || return 1
		fi
		[[ "$output" == *"$MAC/brew/bin/brew install bash git"* && "$output" != *Debian* ]] || return 1
		home_is_empty && [[ ! -s "$FORBIDDEN" ]] || return 1
	done
)

test_bootstrap_without_homebrew_gives_both_commands() (
	make_mac bare
	rm -r -- "$MAC/brew"
	local output
	! output="$(mac_bootstrap BOOTSTRAP_MACOS_PREFIX=/nonexistent BOOTSTRAP_SELECTION=1 \
		bash "$ROOT/bootstrap.sh" </dev/null 2>&1)" || return 1
	[[ "$output" == *'https://brew.sh'* && "$output" == *'brew install bash coreutils flock git grep python3'* ]] || return 1
	home_is_empty && [[ ! -s "$FORBIDDEN" ]]
)

test_bootstrap_refuses_other_processors() (
	local output
	make_mac intel x86_64 0
	! output="$(mac_bootstrap BOOTSTRAP_SELECTION=1 bash "$ROOT/bootstrap.sh" </dev/null 2>&1)" || return 1
	[[ "$output" == *'Apple Silicon'* ]] && home_is_empty || return 1
	make_mac translated x86_64 1
	! output="$(mac_bootstrap BOOTSTRAP_SELECTION=1 bash "$ROOT/bootstrap.sh" </dev/null 2>&1)" || return 1
	[[ "$output" == *'arch -arm64'* ]] && home_is_empty
)

test_bootstrap_restarts_a_file_but_not_a_pipe() (
	make_mac handoff
	local output
	! output="$(mac_bootstrap BOOTSTRAP_BASH_MAJOR=3 BOOTSTRAP_SELECTION=9 bash <"$ROOT/bootstrap.sh" 2>&1)" || return 1
	[[ "$output" == *"| $MAC/brew/bin/bash"* && "$output" != *'unknown choice'* ]] || return 1
	home_is_empty || return 1
	! output="$(mac_bootstrap BOOTSTRAP_BASH_MAJOR=3 BOOTSTRAP_SELECTION=9 bash "$ROOT/bootstrap.sh" </dev/null 2>&1)" || return 1
	[[ "$output" == *'unknown choice: 9'* ]] && home_is_empty
)

test_bootstrap_completes_and_reruns_for_agentbot() (
	make_mac complete
	make_remotes
	local run
	for run in first second; do
		: >"$MAC/calls.log"
		mac_bootstrap BOOTSTRAP_SELECTION=3 bash "$ROOT/bootstrap.sh" </dev/null >"$MAC/$run.out" 2>&1 || {
			cat -- "$MAC/$run.out" >&2
			return 1
		}
		grep -Fq 'agentbot-install install' "$MAC/calls.log" || return 1
		[[ ! -s "$FORBIDDEN" ]] || return 1
	done
	grep -Fq 'Reusing the existing Agentbot checkout' "$MAC/second.out"
)

test_bootstrap_runs_the_dotfiles_choices() (
	make_mac dotfiles-choice
	make_remotes
	local output choice
	for choice in 1 2; do
		: >"$MAC/calls.log"
		output="$(mac_bootstrap BOOTSTRAP_SELECTION="$choice" bash "$ROOT/bootstrap.sh" </dev/null 2>&1)" || return 1
		grep -Fxq 'dotfiles-install --install' "$MAC/calls.log" || return 1
		grep -Fxq 'dotfiles-cli update --yes' "$MAC/calls.log" || return 1
		# Nothing linked a shell file, so no new shell is offered.
		[[ "$output" == *'shell files were not changed'* && "$output" != *'exec bash -l'* ]] || return 1
		[[ ! -s "$FORBIDDEN" ]] || return 1
		grep -q '^agentbot-install' "$MAC/calls.log" && [[ "$choice" == 2 ]] && return 1
	done
	return 0
)

test_an_interrupted_clone_is_reported_and_kept() (
	make_mac interrupted
	make_remotes
	mkdir -p -- "$MAC/home/agentbot"
	printf 'mine\n' >"$MAC/home/agentbot/partial"
	local output
	! output="$(mac_bootstrap BOOTSTRAP_SELECTION=3 bash "$ROOT/bootstrap.sh" </dev/null 2>&1)" || return 1
	[[ "$output" == *'not a Git repository'* && "$(<"$MAC/home/agentbot/partial")" == mine ]]
)

test_an_offline_clone_fails_without_residue() (
	make_mac offline
	local output
	! output="$(mac_bootstrap BOOTSTRAP_SELECTION=3 bash "$ROOT/bootstrap.sh" </dev/null 2>&1)" || return 1
	[[ "$output" == *'could not clone Shared library'* ]] && home_is_empty
)

# --- launchers ----------------------------------------------------------------

test_launchers_start_through_symlinks_from_anywhere() (
	make_mac launchers
	ln -s -- "$ROOT/bin/bin/dotfiles" "$MAC/bin/dotfiles"
	cd /
	local output
	output="$(on_mac "$MAC/bin/dotfiles" help 2>&1)" || return 1
	[[ "$output" == *'Usage: dotfiles'* ]] || return 1
	rm -- "$MAC/brew/bin/flock"
	! output="$(on_mac "$MAC/bin/dotfiles" help 2>&1)" || return 1
	[[ "$output" == *'brew install flock'* ]]
)

check 'the macOS session does nothing on Linux' test_session_is_inert_off_macos
check 'the macOS session puts GNU tools first, once' test_session_puts_gnu_tools_first_once
check 'every missing Homebrew package is named in one command' test_session_names_every_missing_formula
check 'a Mac without Homebrew is told where to get it' test_session_without_homebrew_names_the_installer
check 'the macOS session refuses Rosetta' test_session_refuses_rosetta
check 'an old Bash is replaced once, keeping name and arguments' test_session_restarts_an_old_bash_once
check 'bootstrap stops before writing on an unprepared Mac' test_bootstrap_stops_before_writing_when_unprepared
check 'bootstrap without Homebrew gives both commands' test_bootstrap_without_homebrew_gives_both_commands
check 'bootstrap refuses Intel and translated shells' test_bootstrap_refuses_other_processors
check 'bootstrap restarts a file and gives a pipe the rerun command' test_bootstrap_restarts_a_file_but_not_a_pipe
check 'bootstrap installs Agentbot and reruns without APT or sudo' test_bootstrap_completes_and_reruns_for_agentbot
check 'bootstrap installs and updates Dotfiles on a Mac' test_bootstrap_runs_the_dotfiles_choices
check 'an occupied destination is reported and kept' test_an_interrupted_clone_is_reported_and_kept
check 'an offline clone fails without residue' test_an_offline_clone_fails_without_residue
check 'the launcher starts through a symlink from any directory' test_launchers_start_through_symlinks_from_anywhere

finish_tests
