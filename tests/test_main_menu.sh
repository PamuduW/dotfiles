#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$TEST_DIR/.." && pwd)"

# shellcheck source=tests/lib/harness.sh
# shellcheck disable=SC1091  # Dynamic repository path; validated above.
source "$TEST_DIR/lib/harness.sh"
test_harness_init

# Source only the owned menu units; dependencies are stubbed per test.
# shellcheck source=scripts/lib/components/registry.sh
source "$REPO_DIR/scripts/lib/components/registry.sh"
# shellcheck source=scripts/menus/main.sh
source "$REPO_DIR/scripts/menus/main.sh"
# shellcheck source=scripts/lib/repo_update.sh
source "$REPO_DIR/scripts/lib/repo_update.sh"
# shellcheck source=scripts/menus/initial_setup.sh
source "$REPO_DIR/scripts/menus/initial_setup.sh"
# shellcheck source=scripts/lib/components/menu.sh
_COMP_DESC_LINES=2
source "$REPO_DIR/scripts/lib/components/menu.sh"
# shellcheck source=scripts/lib/components/plan.sh
source "$REPO_DIR/scripts/lib/components/plan.sh"
[[ -f "$REPO_DIR/scripts/menus/libraries.sh" ]] && source "$REPO_DIR/scripts/menus/libraries.sh"

test_harness_report_init

assert_array_equals() {
	local actual_name="$1" expected_name="$2"
	local -n actual="$actual_name" expected="$expected_name"
	[[ "${#actual[@]}" -eq "${#expected[@]}" ]] || return 1
	local i
	for i in "${!expected[@]}"; do
		[[ "${actual[$i]}" == "${expected[$i]}" ]] || return 1
	done
}

test_exact_root_contract() {
	local expected_labels=(
		"Check status"
		"Install Dotfiles"
		"Update"
		"Full update (Dotfiles + Agentbot)"
		"Logs"
		"Restow"
		"GitHub token config"
		"Libraries"
		"Quit"
	)
	# shellcheck disable=SC2034  # Read through a nameref in assert_array_equals.
	local expected_keys=(status install update full_update logs restow github_token libraries quit)
	assert_array_equals _main_menu_labels expected_labels || return 1
	assert_array_equals _main_menu_keys expected_keys || return 1
	local i description
	for i in "${!expected_labels[@]}"; do
		description="$(_main_menu_desc_fn "$i")"
		[[ -n "$description" ]] || return 1
	done
}

test_root_breadcrumb_is_dotfiles() {
	local queue="$TEST_HARNESS_ROOT/root-breadcrumb.queue"
	local captured="$TEST_HARNESS_ROOT/root-breadcrumb.captured"
	printf 'quit\n' >"$queue"
	menu_simple_run() {
		local choice rest="$queue.rest"
		printf '%s\n%s\n%s\n' \
			"$MENU_SIMPLE_TITLE" "$MENU_SIMPLE_BREADCRUMB" "$MENU_SIMPLE_HINT" >"$captured"
		IFS= read -r choice <"$queue"
		tail -n +2 "$queue" >"$rest"
		mv -f -- "$rest" "$queue"
		MENU_SIMPLE_RESULT="$choice"
	}
	(main_menu_loop)
	[[ "$(sed -n '1p' "$captured")" == 'Dotfiles' ]] || return 1
	[[ "$(sed -n '2p' "$captured")" == 'Dotfiles' ]] || return 1
	[[ "$(sed -n '3p' "$captured")" == 'Up/Down navigate   Enter confirm' ]]
}

test_direct_status_install_update_dispatch() (
	local calls="$TEST_HARNESS_ROOT/direct.calls" pauses=0 clears=0
	: >"$calls"
	# shellcheck disable=SC2317  # Test doubles invoked indirectly by menu dispatch.
	print_status_summary_all() { printf '%s\n' status >>"$calls"; }
	# shellcheck disable=SC2317
	run_initial_setup_flow() { printf '%s\n' install >>"$calls"; }
	# shellcheck disable=SC2317
	run_update_flow() { printf '%s\n' update >>"$calls"; }
	ui_pause() { pauses=$((pauses + 1)); }
	# shellcheck disable=SC2317
	ui_clear() { clears=$((clears + 1)); }
	_main_menu_dispatch status || return 1
	_main_menu_dispatch install || return 1
	_main_menu_dispatch update || return 1
	[[ "$(printf '%s ' "$(<"$calls")")" == *status* ]] || return 1
	[[ "$(<"$calls")" == $'status\ninstall\nupdate' ]] || return 1
	[[ "$pauses" -eq 3 ]] || return 1
	[[ "$clears" -eq 4 ]]
)

test_install_dispatch_gates_repository_before_menu() (
	local calls="$TEST_HARNESS_ROOT/install-gate.calls"
	: >"$calls"
	repo_update_run() {
		printf 'gate:%s\n' "$1" >>"$calls"
		local -n result_ref="$4"
		result_ref=(["outcome"]=current)
	}
	run_initial_setup_flow() { printf 'setup\n' >>"$calls"; }
	ui_clear() { :; }
	ui_pause() { :; }
	DOTFILES_DIR=/tmp/dotfiles-test-repo
	_main_menu_dispatch install || return 1
	# Checked line by line rather than as one blob: the shared root is a real
	# path, and $'...' would compare it literally instead of expanding it.
	[[ "$(sed -n '1p' "$calls")" == "gate:$DOTFILES_SHARED_ROOT" ]] || return 1
	[[ "$(sed -n '2p' "$calls")" == "gate:$DOTFILES_DIR" ]] || return 1
	[[ "$(sed -n '3p' "$calls")" == setup ]]
)

test_install_dispatch_blocks_when_repository_is_not_ready() (
	local calls="$TEST_HARNESS_ROOT/install-gate-blocked.calls"
	: >"$calls"
	repo_update_run() {
		printf 'gate:%s\n' "$1" >>"$calls"
		local -n result_ref="$4"
		result_ref=(["outcome"]=stopped)
		return 1
	}
	run_initial_setup_flow() { printf 'setup\n' >>"$calls"; }
	ui_clear() { :; }
	ui_pause() { :; }
	DOTFILES_DIR=/tmp/dotfiles-test-repo
	_main_menu_dispatch install || return 1
	# Stopped at the shared library, so this repository is never reached.
	[[ "$(<"$calls")" == "gate:$DOTFILES_SHARED_ROOT" ]]
)

test_install_repo_gate_uses_repository_update_topic() (
	local output
	unset NO_COLOR
	DOTFILES_DIR=/tmp/dotfiles-test-repo
	C_BOLD=$'\033[1m' C_CYAN=$'\033[36m' C_YELLOW=$'\033[33m' C_RESET=$'\033[0m'
	repo_update_preflight() {
		local -n result_ref="$3"
		result_ref=(["safe"]=1 ["state"]=behind ["outcome"]=stopped ["reason"]=behind ["approved"]=0 ["dirty"]=0 ["changes"]='' ["upstream"]=origin/main ["dir"]="$1" ["label"]="$2" ["ahead"]=0 ["behind"]=1)
	}
	repo_update_apply() {
		local -n result_ref="$1"
		result_ref["outcome"]=current
	}
	ui_confirm_yes_no() { return 0; }
	output="$(_dotfiles_install_repo_gate 2>&1)" || return 1
	[[ "$output" == *'=== Repository update ==='* ]] || return 1
	[[ "$output" != *'==Repository update=='* ]] || return 1
	[[ "$output" == *'component'* && "$output" == *'dotfiles repo'* && "$output" == *'origin/main'* ]] || return 1
	[[ "$output" == *$'\033[33m1 commit(s) behind\033[0m'* && "$output" == *$'\033[36mpull --ff-only\033[0m'* ]]
)

test_install_repo_gate_returns_changed_repository_after_fast_forward() (
	DOTFILES_DIR=/tmp/dotfiles-test-repo
	repo_update_preflight() {
		local -n result_ref="$3"
		result_ref=(["safe"]=1 ["state"]=current ["outcome"]=current ["reason"]=current ["approved"]=0 ["dirty"]=0 ["changes"]='' ["upstream"]=origin/main ["dir"]="$1" ["label"]="$2" ["ahead"]=0 ["behind"]=0)
	}
	repo_update_request_approval() {
		local -n result_ref="$1"
		result_ref["approved"]=1
	}
	repo_update_apply() {
		local -n result_ref="$1"
		result_ref["outcome"]=repository_changed
	}
	set +e
	local output
	output="$(_dotfiles_install_repo_gate 2>&1)"
	local rc=$?
	set -e
	[[ "$rc" -eq 2 && "$output" == *'Repository fast-forward succeeded'* && "$output" == *'Run setup again when ready.'* ]]
)

test_required_breadcrumb_literals() {
	local status_fn component_fn plan_fn
	status_fn="$(declare -f print_status_summary_all)"
	component_fn="$(declare -f component_menu)"
	plan_fn="$(declare -f show_plan)"
	[[ "$status_fn" == *'ui_print_header "Check status" "Dotfiles › Check status"'* ]] || return 1
	[[ "$component_fn" == *"MENU_CB_TITLE='Install Dotfiles'"* && "$component_fn" == *"MENU_CB_BREADCRUMB='Dotfiles › Install Dotfiles'"* ]] || return 1
	[[ "$plan_fn" == *'ui_print_header "Execution plan" "Dotfiles › Install Dotfiles › Execution plan"'* ]]
}

test_cancel_redraws_and_quit_returns() {
	local queue="$TEST_HARNESS_ROOT/cancel-quit.queue" output
	printf 'CANCEL\nquit\n' >"$queue"
	menu_simple_run() {
		local choice rest="$queue.rest"
		IFS= read -r choice <"$queue"
		tail -n +2 "$queue" >"$rest"
		mv -f -- "$rest" "$queue"
		if [[ "$choice" == 'CANCEL' ]]; then
			return 1
		fi
		MENU_SIMPLE_RESULT="$choice"
	}
	output="$({
		main_menu_loop
		printf '%s\n' LOOP_RETURNED
	})"
	[[ "$output" == *LOOP_RETURNED* ]] || return 1
	[[ ! -s "$queue" ]]
}

test_failed_action_pauses_once() {
	local pauses=0 rc
	# shellcheck disable=SC2317  # Test double invoked indirectly by menu dispatch.
	print_status_summary_all() {
		printf '%s\n' 'status failed' >&2
		return 42
	}
	ui_pause() { pauses=$((pauses + 1)); }
	set +e
	_main_menu_dispatch status >/dev/null 2>&1
	rc=$?
	set -e
	[[ "$rc" -eq 42 ]] || return 1
	[[ "$pauses" -eq 1 ]]
}

test_partial_install_is_reported_not_called_a_failure() {
	# The installer's own summary says "N ok, M need attention". Printing
	# "Action failed" straight after contradicted it, and full_update.sh and
	# bootstrap.sh already treated this status as a completed run.
	local pauses=0 rc output
	# shellcheck disable=SC2317  # Test double invoked indirectly by menu dispatch.
	run_install_action() {
		printf 'Install finished — 19 ok, 1 need attention.\n'
		return "${DOTFILES_INSTALL_PARTIAL_RC:-4}"
	}
	ui_clear() { :; }
	ui_pause() { pauses=$((pauses + 1)); }
	local captured
	captured="$(mktemp)"
	set +e
	# Not $(...): the pause counter must survive, and a command substitution
	# would increment it in a subshell.
	_main_menu_dispatch install >"$captured" 2>&1
	rc=$?
	set -e
	output="$(<"$captured")"
	rm -f -- "$captured"
	[[ "$rc" -eq 0 ]] || return 1
	[[ "$output" != *'Action failed'* ]] || return 1
	[[ "$output" == *'need attention'* ]] || return 1
	[[ "$pauses" -eq 1 ]]
}

test_a_real_failure_is_still_reported_as_one() {
	# The partial status must not become a blanket amnesty.
	local rc output
	# shellcheck disable=SC2317  # Test double invoked indirectly by menu dispatch.
	run_install_action() { return 5; }
	ui_clear() { :; }
	ui_pause() { :; }
	set +e
	output="$(_main_menu_dispatch install 2>&1)"
	rc=$?
	set -e
	[[ "$rc" -eq 5 ]] || return 1
	[[ "$output" == *'Action failed (exit 5).'* ]]
}

test_changed_repository_skips_pause_and_marks_parent_to_quit() (
	local pauses=0
	run_update_flow() {
		return 2
	}
	ui_clear() { :; }
	ui_pause() { pauses=$((pauses + 1)); }
	_main_menu_run_direct_action run_update_flow || return 1
	[[ "$pauses" -eq 0 && "${DOTFILES_EXIT_AFTER_REPOSITORY_UPDATE:-false}" == true ]]
)

test_changed_repository_exits_dotfiles_menu_without_redraw() (
	local calls="$TEST_HARNESS_ROOT/changed-repository-menu.calls"
	: >"$calls"
	menu_simple_run() {
		printf x >>"$calls"
		[[ "$(wc -c <"$calls")" -eq 1 ]] || return 1
		MENU_SIMPLE_RESULT=update
	}
	_main_menu_dispatch() { DOTFILES_EXIT_AFTER_REPOSITORY_UPDATE=true; }
	main_menu_loop || return 1
	[[ "$(wc -c <"$calls")" -eq 1 ]]
)
test_deferred_actions_are_safe_when_undefined() {
	local pauses=0 action output output_file="$TEST_HARNESS_ROOT/deferred.output"
	unset -f github_token_menu libraries_menu 2>/dev/null || true
	ui_pause() { pauses=$((pauses + 1)); }
	test_harness_reset_logs
	for action in github_token libraries; do
		_main_menu_dispatch "$action" >"$output_file" || return 1
		output="$(<"$output_file")"
		[[ "$output" == *'not available'* ]] || return 1
	done
	[[ "$pauses" -eq 2 ]] || return 1
	[[ ! -s "$TEST_COMMAND_LOG" && ! -s "$TEST_URL_LOG" ]]
}

test_deferred_actions_call_defined_hooks() {
	local calls="$TEST_HARNESS_ROOT/deferred.calls"
	: >"$calls"
	# shellcheck disable=SC2317  # Test doubles invoked indirectly by menu dispatch.
	github_token_menu() { printf '%s\n' github_token >>"$calls"; }
	# shellcheck disable=SC2317
	libraries_menu() { printf '%s\n' libraries >>"$calls"; }
	# shellcheck disable=SC2317
	_main_menu_dispatch github_token || return 1
	_main_menu_dispatch libraries || return 1
	[[ "$(<"$calls")" == $'github_token\nlibraries' ]]
}

test_libraries_menu_contains_command_and_package_libs() {
	local capture="$TEST_HARNESS_ROOT/libraries-menu.capture"
	menu_simple_run() {
		printf '%s|%s|%s|%s\n' "$MENU_SIMPLE_TITLE" "$MENU_SIMPLE_BREADCRUMB" \
			"${MENU_SIMPLE_LABELS[*]}" "${MENU_SIMPLE_KEYS[*]}" >>"$capture"
		printf '%s\n' "${MENU_SIMPLE_HINT:-}" >>"$capture"
		return 1
	}
	libraries_menu
	[[ "$(<"$capture")" == $'Libraries|Dotfiles › Libraries|Command lib Package lib|command_lib package_lib\nUp/Down navigate   Enter confirm   q back' ]]
}

# Every command in the public catalog is reachable without the command line.
# doctor, logs and restow were CLI-only: a menu operator could not see what
# needed attention, read a run's log, or repair a clobbered link.
test_every_public_command_is_reachable_from_the_menu() (
	source "$REPO_DIR/scripts/lib/command_metadata.sh"
	# menu is the TUI itself; commands, packages and help are the Libraries
	# child menu, which the root reaches through the libraries key; and doctor
	# is Check status, which prints the suggestions that were doctor's only
	# non-duplicated content.
	# Subscripts quoted: bash evaluates an unquoted one as arithmetic, and
	# shfmt duly reformats [full-update] into [full - update].
	local -A reached=(
		[menu]=1 [commands]=1 [packages]=1 [help]=1
		[status]=1 [update]=1 ['full-update']=1
		[doctor]=1 [logs]=1 [restow]=1
	)
	local key missing=()
	for key in "${DOTFILES_COMMAND_KEYS[@]}"; do
		[[ -n "${reached[$key]:-}" ]] || missing+=("$key")
	done
	((${#missing[@]} == 0)) || {
		printf 'commands with no way in from the menu: %s\n' "${missing[*]}" >&2
		return 1
	}
	# And the two that were added really are wired to the root menu.
	for key in logs restow; do
		[[ " ${_main_menu_keys[*]} " == *" $key "* ]] || return 1
	done
)

expect_success 'root labels and keys match the standalone contract' test_exact_root_contract
expect_success 'every public command is reachable from the menu' test_every_public_command_is_reachable_from_the_menu
expect_success 'root title, breadcrumb, and hint are normalized' test_root_breadcrumb_is_dotfiles
expect_success 'status, install, and update dispatch directly' test_direct_status_install_update_dispatch
expect_success 'install gates the repository before opening setup' test_install_dispatch_gates_repository_before_menu
expect_success 'install blocks when the repository gate is not ready' test_install_dispatch_blocks_when_repository_is_not_ready
expect_success 'install repository gate shows the update topic' test_install_repo_gate_uses_repository_update_topic
expect_success 'install returns the changed-repository exit after fast-forward' test_install_repo_gate_returns_changed_repository_after_fast_forward
expect_success 'status, picker, and plan breadcrumbs are exact' test_required_breadcrumb_literals
expect_success 'root cancel redraws and explicit Quit returns cleanly' test_cancel_redraws_and_quit_returns
expect_success 'failed direct action pauses exactly once and returns failure' test_failed_action_pauses_once
expect_success 'a partial install is reported, not called a failure' test_partial_install_is_reported_not_called_a_failure
expect_success 'a real failure is still reported as one' test_a_real_failure_is_still_reported_as_one
expect_success 'libraries menu lists both libraries' test_libraries_menu_contains_command_and_package_libs
expect_success 'changed-repository updates skip pause and mark the parent to quit' test_changed_repository_skips_pause_and_marks_parent_to_quit
expect_success 'repository changes exit the Dotfiles menu without a redraw' test_changed_repository_exits_dotfiles_menu_without_redraw
expect_success 'undefined deferred actions are unavailable and non-mutating' test_deferred_actions_are_safe_when_undefined
expect_success 'defined deferred hooks are dispatched without root rewiring' test_deferred_actions_call_defined_hooks

finish_tests
