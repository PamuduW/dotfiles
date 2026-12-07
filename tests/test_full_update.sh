#!/usr/bin/env bash
# shellcheck shell=bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$TEST_DIR/.." && pwd)"
source "$TEST_DIR/lib/harness.sh"
test_harness_init
test_harness_report_init

DOTFILES_DIR="$REPO_DIR"
_msg() { printf '%s\n' "$*"; }
_err() { printf '%s\n' "$*" >&2; }
C_BOLD='' C_ORANGE='' C_GREEN='' C_RESET=''
# full_update.sh prints its three section headings through rt_print_header. The
# real command has it -- `dotfiles_load_command full-update` pulls in the shared
# report table -- but this file sources full_update.sh on its own, so every run
# wrote "rt_print_header: command not found" to stderr three times per test.
# Harmless, and it buried the one real failure here under a hundred lines of it.
# shellcheck source=/dev/null
source "$DOTFILES_SHARED_LIB/tui/report_table.sh"
# full_update.sh times each section through the helpers beside log_step. The
# real command has them -- `dotfiles_load_command full-update` pulls in the
# installer logging -- and this file sources full_update.sh on its own.
# shellcheck source=scripts/lib/installers/logging.sh
source "$REPO_DIR/scripts/lib/installers/logging.sh"
[[ -f "$REPO_DIR/scripts/lib/full_update.sh" ]] && source "$REPO_DIR/scripts/lib/full_update.sh"
# From install_dispatch.sh, which the real command loads first.
dotfiles_shell_config_snapshot() { printf 'snapshot-%s' "${TEST_SHELL_FILES:-a}"; }

test_force_flag_reaches_the_installers_and_survives_a_restart() (
	# The unattended equivalent of the plan screen's `x`. A repository change
	# restarts full-update through exec, so the flag has to be carried across
	# that restart or the run quietly drops back to skipping everything already
	# present -- the opposite of what was asked for.
	local events="$TEST_HARNESS_ROOT/full-update-force.events"
	: >"$events"
	_dotfiles_run_update() {
		printf 'force=%s\n' "${DOTFILES_FORCE_REINSTALL:-unset}" >>"$events"
		printf 'exported=%s\n' "$(bash -c 'printf "%s" "${DOTFILES_FORCE_REINSTALL:-unset}"')" >>"$events"
	}
	full_update_print_identity() { :; }
	full_update_run_agentbot() { :; }
	full_update_postflight() { :; }

	cmd_full_update --force >/dev/null || return 1
	grep -Fqx 'force=1' "$events" || return 1
	# Exported, so the installers in any child see it too.
	grep -Fqx 'exported=1' "$events" || return 1

	# Restarting after a repository change re-passes the flag rather than
	# leaning on the inherited environment.
	full_update_restart_dotfiles() { printf '%s\n' "$*" >"$TEST_HARNESS_ROOT/full-update-force.restart"; }
	_dotfiles_run_update() { return 2; }
	repo_update_print_changed() { :; }
	cmd_full_update --force >/dev/null || true
	local restart_line
	restart_line="$(<"$TEST_HARNESS_ROOT/full-update-force.restart")"
	[[ "$restart_line" == '--resume-after-dotfiles-repo --force' ]] || return 1

	# And an ambient value does not force a run that did not ask for it.
	: >"$events"
	_dotfiles_run_update() {
		printf 'force=%s\n' "${DOTFILES_FORCE_REINSTALL:-unset}" >>"$events"
	}
	DOTFILES_FORCE_REINSTALL=1 cmd_full_update >/dev/null || return 1
	grep -Fqx 'force=0' "$events"
)

test_full_update_loads_everything_its_install_phase_needs() (
	# Break caught: full-update installs as well as updates, and its module list
	# was written by hand. It missed run_docker, menu_tty_cols and PKG_FILE, so
	# Portainer failed outright and both apt components installed nothing while
	# their probes still reported "installed" in the summary.
	#
	# Driven through the real loader, not a restated list, so it cannot drift
	# again the same way.
	local probe
	probe="$(
		export DOTFILES_DIR="$REPO_DIR" DOTFILES_SOURCE_ONLY=1
		source "$REPO_DIR/bin/bin/dotfiles" >/dev/null 2>&1
		dotfiles_load_command full-update >/dev/null 2>&1 || exit 1
		for fn in run_install comp_install run_docker menu_tty_cols \
			read_packages_by_tags install_portainer apply_git_config \
			full_update_select_applied_components; do
			declare -F "$fn" >/dev/null || printf 'missing-fn:%s\n' "$fn"
		done
		[[ -n "${PKG_FILE:-}" ]] || printf 'missing-var:PKG_FILE\n'
		# The packages file has to exist, not merely be named: an unbound or
		# wrong PKG_FILE reads as "no packages for tags" rather than an error.
		[[ -f "${PKG_FILE:-/nonexistent}" ]] || printf 'unreadable:PKG_FILE\n'
	)" || return 1
	[[ -z "$probe" ]] || {
		printf 'full-update cannot install: %s\n' "$probe" >&2
		return 1
	}
)

test_operator_input_components_are_never_installed_by_full_update() (
	# Break caught: full-update selected git_identity, whose installer needs a
	# name and email that only the menu collects, and the run died on an unbound
	# SETUP_GIT_NAME before installing anything. A full update has nobody to
	# ask, so that is initial-setup work.
	local installed="$TEST_HARNESS_ROOT/full-update-input.installed"
	: >"$installed"
	COMP_KEYS=(git_identity docker)
	declare -A COMP_ON=()
	collect_component_probe_results() {
		local -n out="$1"
		# Both read as present; only the one needing input is excluded.
		out=(["git_identity"]=configured ["docker"]=installed)
	}
	run_install() {
		local key
		for key in "${COMP_KEYS[@]}"; do
			[[ "${COMP_ON[$key]}" -eq 1 ]] && printf '%s\n' "$key" >>"$installed"
		done
		return 0
	}

	full_update_install_applied_components >/dev/null || return 1
	[[ "$(<"$installed")" == docker ]]
)

test_full_update_leaves_version_upkeep_to_the_update_steps() (
	# Break caught: a full update ran each tool's installer ("install Go
	# latest") and then its update step, every day. Present tools with an
	# update step are updated, not reinstalled, unless --force asks for it.
	local installed="$TEST_HARNESS_ROOT/full-update-kept.installed"
	COMP_KEYS=(go docker dotfiles)
	declare -A COMP_ON=()
	collect_component_probe_results() {
		local -n out="$1"
		out=(["go"]=installed ["docker"]=installed ["dotfiles"]=configured)
	}
	run_install() {
		local key
		for key in "${COMP_KEYS[@]}"; do
			[[ "${COMP_ON[$key]}" -eq 1 ]] && printf '%s\n' "$key" >>"$installed"
		done
		return 0
	}
	: >"$installed"
	DOTFILES_FORCE_REINSTALL=0 full_update_install_applied_components >/dev/null || return 1
	[[ "$(tr '\n' ' ' <"$installed")" == 'docker dotfiles ' ]] || return 1
	: >"$installed"
	DOTFILES_FORCE_REINSTALL=1 full_update_install_applied_components >/dev/null || return 1
	[[ "$(tr '\n' ' ' <"$installed")" == 'go docker dotfiles ' ]]
)

test_full_update_installs_only_components_that_probe_as_present() (
	# Roadmap item 2: full-update is install + update, so install-time work
	# stops drifting. The selection is derived from probes and must never add a
	# component the operator did not choose.
	local installed="$TEST_HARNESS_ROOT/full-update-selection.installed"
	: >"$installed"
	COMP_KEYS=(present_one configured_one absent_one skipped_one)
	declare -A COMP_ON=()
	collect_component_probe_results() {
		local -n out="$1"
		out=(
			["present_one"]=installed
			["configured_one"]=configured
			["absent_one"]=missing
			["skipped_one"]=skipped
		)
	}
	run_install() {
		local key
		for key in "${COMP_KEYS[@]}"; do
			[[ "${COMP_ON[$key]}" -eq 1 ]] && printf '%s\n' "$key" >>"$installed"
		done
		return 0
	}

	full_update_install_applied_components >/dev/null || return 1
	[[ "$(<"$installed")" == $'present_one\nconfigured_one' ]]
)

test_an_unverifiable_component_is_reinstalled_and_said_so() (
	# `check` means the probe reached no verdict, not that the component is
	# absent -- Portainer reads that way in any session predating the docker
	# group. Skipping it would be the silent drift this item exists to fix, so
	# it is reinstalled and the run names what it guessed about.
	local installed="$TEST_HARNESS_ROOT/full-update-unverified.installed"
	: >"$installed"
	COMP_KEYS=(solid unverified gone)
	declare -A COMP_ON=()
	collect_component_probe_results() {
		local -n out="$1"
		out=(["solid"]=installed ["unverified"]=check ["gone"]=missing)
	}
	comp_probe() { printf 'check|still no verdict\n'; }
	run_install() {
		local key
		for key in "${COMP_KEYS[@]}"; do
			[[ "${COMP_ON[$key]}" -eq 1 ]] && printf '%s\n' "$key" >>"$installed"
		done
		return 0
	}

	local output
	output="$(full_update_install_applied_components)" || return 1
	[[ "$(<"$installed")" == $'solid\nunverified' ]] || return 1
	[[ "$output" == *'could not verify, reinstalling anyway: unverified'* ]] || return 1
	# Only the guess is named, not everything that was installed.
	[[ "$output" != *solid* ]]
)

test_a_probe_that_ran_out_of_time_is_asked_again_before_reinstalling() (
	# Boost's probe timed out once at the start of a busy run, and a current
	# Boost was reinstalled and named as unverified.
	local installed="$TEST_HARNESS_ROOT/full-update-retry.installed"
	local timeouts="$TEST_HARNESS_ROOT/full-update-retry.timeouts"
	: >"$installed"
	COMP_KEYS=(boost_cli)
	declare -A COMP_ON=()
	collect_component_probe_results() {
		local -n out="$1"
		out=(["boost_cli"]=check)
	}
	comp_probe() {
		printf '%s\n' "${COMP_PROBE_TIMEOUT_SECONDS:-}" >"$timeouts"
		printf 'installed|boost v1 (Dotfiles managed)\n'
	}
	run_install() {
		[[ "${COMP_ON[boost_cli]}" -eq 1 ]] && printf 'boost_cli\n' >>"$installed"
		return 0
	}
	local output
	full_update_select_applied_components
	[[ "${COMP_ON[boost_cli]}" -eq 0 ]] || return 1
	[[ "$(<"$timeouts")" == 10 ]] || return 1
	output="$(full_update_install_applied_components)" || return 1
	[[ ! -s "$installed" ]] || return 1
	[[ "$output" != *'could not verify'* ]]
)

test_components_needing_attention_do_not_stop_the_update() (
	# The installer returns a distinct status for "finished, but N components
	# need attention". The update phases after it are independent.
	COMP_KEYS=(one)
	declare -A COMP_ON=()
	collect_component_probe_results() {
		local -n out="$1"
		out=(["one"]=installed)
	}
	run_install() { return "${DOTFILES_INSTALL_PARTIAL_RC:-4}"; }

	full_update_install_applied_components >/dev/null
)

# One GitHub download that came back 401 skipped the whole Agentbot half, its
# postflight, and the timing summary. Agentbot is a separate program: a failed
# Dotfiles step says nothing about whether it can be updated.
test_a_failed_update_step_does_not_skip_agentbot() (
	local events="$TEST_HARNESS_ROOT/full-update-degraded.events"
	local output rc=0
	: >"$events"
	_dotfiles_run_update() { return "${DOTFILES_UPDATE_PARTIAL_RC:-4}"; }
	full_update_print_identity() { :; }
	agentbot() {
		printf 'agentbot:%s\n' "$*" >>"$events"
		[[ "$*" == 'full' || "$*" == doctor ]]
	}
	cmd_doctor() { return 0; }

	output="$(cmd_full_update 2>&1)" || rc=$?
	grep -Fqx 'agentbot:full' "$events" || return 1
	# Still a failed run: the operator is told the machine needs attention.
	[[ "$rc" -eq 1 ]] || return 1
	[[ "$output" == *'Agentbot still ran'* ]] || return 1
	[[ "$output" != *'Full system update completed.'* ]]
)

# Review 2, R2-10: the installer's "finished, some components need attention"
# became 0 without a trace, so clean updates and Doctors ended the run as
# "Full system update completed".
test_a_partial_install_is_not_reported_as_completed() (
	local output rc=0
	full_update_select_applied_components() { :; }
	run_install() { return "${DOTFILES_INSTALL_PARTIAL_RC:-4}"; }
	_dotfiles_run_update() { "$4"; }
	full_update_print_identity() { :; }
	agentbot() { [[ "$*" == 'full' || "$*" == doctor ]]; }
	cmd_doctor() { return 0; }

	output="$(cmd_full_update 2>&1)" || rc=$?
	[[ "$rc" -eq 1 ]] || return 1
	[[ "$output" == *'needs attention'* ]] || return 1
	[[ "$output" != *'Full system update completed'* ]]
)

# The Dotfiles-only machine takes the same position.
test_a_failed_update_step_is_reported_without_agentbot_too() (
	local output rc=0
	_dotfiles_run_update() { return "${DOTFILES_UPDATE_PARTIAL_RC:-4}"; }
	full_update_agentbot_is_absent() { return 0; }
	cmd_doctor() { return 0; }

	output="$(cmd_full_update 2>&1)" || rc=$?
	[[ "$rc" -eq 1 ]] || return 1
	[[ "$output" == *'needs attention'* ]]
)

test_install_runs_between_the_repository_gate_and_downstream_updates() (
	# Bootstrap and full-update must apply things in the same order or they
	# converge on different machine state.
	local events="$TEST_HARNESS_ROOT/full-update-order.events"
	: >"$events"
	_dotfiles_run_update() {
		printf 'repo-gate\n' >>"$events"
		[[ -n "${4:-}" ]] || return 1
		"$4" || return $?
		printf 'downstream\n' >>"$events"
	}
	full_update_install_applied_components() { printf 'install\n' >>"$events"; }
	agentbot() { [[ "$*" == 'full' || "$*" == doctor ]]; }

	cmd_full_update >/dev/null || return 1
	[[ "$(<"$events")" == $'repo-gate\ninstall\ndownstream' ]]
)

test_success_runs_dotfiles_then_agentbot_full() (
	local events="$TEST_HARNESS_ROOT/full-update-success.events"
	: >"$events"
	_dotfiles_run_update() {
		printf 'dotfiles:%s:%s\n' "$1" "$2" >>"$events"
		[[ "$1" == _dotfiles_approve_repo_update && "$2" == true ]]
	}
	_dotfiles_approve_repo_update() {
		printf 'unexpected-confirm\n' >>"$events"
		return 0
	}
	agentbot() {
		printf 'agentbot:%s:confirm=%s\n' "$*" "${AGENTBOT_INSTALL_CONFIRM:-unset}" >>"$events"
		[[ "$*" == 'full' || "$*" == doctor ]]
	}

	cmd_full_update >/dev/null || return 1
	[[ "$(<"$events")" == $'dotfiles:_dotfiles_approve_repo_update:true\nagentbot:full:confirm=yes\nagentbot:doctor:confirm=unset' ]]
)

test_the_shell_snapshot_predates_the_repository_step_and_survives_a_restart() (
	# A fast-forward can change .bashrc, so the install's "restart your shell"
	# notice compares against what was there before it, across the exec.
	local events="$TEST_HARNESS_ROOT/full-update-snapshot.events"
	: >"$events"
	_dotfiles_run_update() {
		printf '%s\n' "$(bash -c 'printf "%s" "${DOTFILES_SHELL_SNAPSHOT:-unset}"')" >>"$events"
	}
	full_update_print_identity() { :; }
	full_update_run_agentbot() { :; }
	full_update_postflight() { :; }

	DOTFILES_SHELL_SNAPSHOT=inherited cmd_full_update >/dev/null || return 1
	TEST_SHELL_FILES=b DOTFILES_SHELL_SNAPSHOT=snapshot-a \
		cmd_full_update --resume-after-dotfiles-repo >/dev/null || return 1
	[[ "$(<"$events")" == $'snapshot-a\nsnapshot-a' ]]
)
test_dotfiles_change_restarts_once_and_second_change_stops() (
	local events="$TEST_HARNESS_ROOT/full-update-dotfiles-restart.events"
	: >"$events"
	_dotfiles_run_update() { return 2; }
	full_update_restart_dotfiles() {
		printf 'restart:%s\n' "$*" >>"$events"
		return 72
	}

	local rc=0
	cmd_full_update >/dev/null 2>&1 || rc=$?
	[[ "$rc" -eq 72 && "$(<"$events")" == 'restart:--resume-after-dotfiles-repo' ]] || return 1
	rc=0
	cmd_full_update --resume-after-dotfiles-repo >/dev/null 2>&1 || rc=$?
	[[ "$rc" -eq 1 && "$(wc -l <"$events")" -eq 1 ]]
)

# Agentbot owns its own install-then-update sequencing and restart budget now,
# so Dotfiles only reads its exit contract. Exit 2 means the Agentbot checkout
# moved forward mid-run and the user should rerun.
test_agentbot_repository_change_stops_with_guidance() (
	local output rc=0
	_dotfiles_run_update() { return 0; }
	agentbot() { return 2; }

	output="$(cmd_full_update 2>&1)" || rc=$?
	[[ "$rc" -eq 1 ]] || return 1
	[[ "$output" == *'rerun dotfiles full-update'* ]]
)

test_agentbot_failure_propagates_its_status() (
	local rc=0
	_dotfiles_run_update() { return 0; }
	agentbot() { return 23; }

	cmd_full_update >/dev/null 2>&1 || rc=$?
	[[ "$rc" -eq 23 ]]
)

test_missing_agentbot_is_reported_not_ignored() (
	# An Agentbot checkout that exists whose launcher is not on PATH: broken,
	# and still a failure. Since absent and unreachable became different
	# things, which of the two this is depends on whether a checkout is found
	# at the expected home -- and this test did not say. It passed on a
	# developer's machine, where the workspace keeps agentbot and dotfiles side
	# by side so one was always there, and failed on CI, which checks out this
	# repository alone. Its two newer siblings pin the home; so does it now.
	local rc=0 present="$TEST_HARNESS_ROOT/unreachable-agentbot"
	mkdir -p -- "$present"
	export FULL_UPDATE_EXPECTED_AGENTBOT_HOME="$present"
	_dotfiles_run_update() { return 0; }
	command() {
		[[ "$*" == '-v agentbot' ]] && return 1
		builtin command "$@"
	}

	cmd_full_update >/dev/null 2>&1 || rc=$?
	[[ "$rc" -eq 127 ]]
)

test_full_update_resolves_identity_without_printing_it() (
	# The launchers and checkouts are facts about the machine, not about the
	# run, and naming all four on every run was four lines the operator had not
	# asked for. Resolution still happens -- the refusal beside this test is
	# what it is for -- and says nothing when everything is where it belongs.
	local fake_root="$TEST_HARNESS_ROOT/agentbot" output
	mkdir -p "$fake_root/bin"
	printf '#!/bin/sh\nexit 0\n' >"$fake_root/bin/agentbot"
	chmod 700 "$fake_root/bin/agentbot"
	command() {
		[[ "$*" == '-v agentbot' ]] && {
			printf '%s\n' "$fake_root/bin/agentbot"
			return 0
		}
		builtin command "$@"
	}
	output="$(FULL_UPDATE_EXPECTED_AGENTBOT_HOME="$fake_root" full_update_print_identity 2>&1)" || return 1
	[[ -z "$output" ]]
)

test_full_update_refuses_unexpected_agentbot_checkout() (
	local fake_root="$TEST_HARNESS_ROOT/unexpected-agentbot" rc=0 output
	mkdir -p "$fake_root/bin"
	printf '#!/bin/sh\nexit 0\n' >"$fake_root/bin/agentbot"
	chmod 700 "$fake_root/bin/agentbot"
	command() {
		[[ "$*" == '-v agentbot' ]] && {
			printf '%s\n' "$fake_root/bin/agentbot"
			return 0
		}
		builtin command "$@"
	}
	output="$(FULL_UPDATE_EXPECTED_AGENTBOT_HOME="$TEST_HARNESS_ROOT/expected-agentbot" full_update_print_identity 2>&1)" || rc=$?
	[[ "$rc" -ne 0 ]] || return 1
	grep -Fq 'Refusing unexpected Agentbot checkout' <<<"$output"
)

test_postflight_distinguishes_warnings_errors_and_health() (
	local output rc=0
	cmd_doctor() { return 0; }
	agentbot() {
		[[ "$*" == doctor ]] && return 0
		return 64
	}
	output="$(full_update_postflight)" || rc=$?
	[[ "$rc" -eq 0 && "$output" == *'Full system update completed.'* ]] || return 1

	full_update_agentbot_doctor() { return 10; }
	rc=0
	output="$(full_update_postflight)" || rc=$?
	[[ "$rc" -eq 0 && "$output" == *'completed with warnings'* ]] || return 1

	full_update_agentbot_doctor() { return 0; }
	cmd_doctor() { return 1; }
	rc=0
	output="$(full_update_postflight)" || rc=$?
	[[ "$rc" -ne 0 && "$output" == *'Updates succeeded; system needs attention'* ]]
)

test_agentbot_doctor_warning_output_maps_to_warning_state() (
	local fixture_output expected_rc actual_rc output scenario
	agentbot() {
		[[ "$*" == doctor ]] || return 64
		printf '%s\n' "$fixture_output"
	}
	cmd_doctor() { return 0; }
	FULL_UPDATE_DOTFILES_DEGRADED=false
	for scenario in current colored legacy healthy; do
		expected_rc=10
		case "$scenario" in
		current) fixture_output='0 ok, 2 need attention.' ;;
		colored) fixture_output=$'0 ok, \033[33m12 need attention\033[0m.' ;;
		legacy) fixture_output='0 error(s), 5 warning(s).' ;;
		healthy)
			fixture_output='0 ok, 0 need attention.'
			expected_rc=0
			;;
		esac
		actual_rc=0
		output="$(full_update_agentbot_doctor)" || actual_rc=$?
		[[ "$actual_rc" == "$expected_rc" && "$output" == "$fixture_output" ]] || return 1
		actual_rc=0
		output="$(full_update_postflight)" || actual_rc=$?
		[[ "$actual_rc" == 0 ]] || return 1
		if [[ "$scenario" == healthy ]]; then
			[[ "$output" == *'Full system update completed.'* && "$output" != *'completed with warnings'* ]] || return 1
		else
			[[ "$output" == *'Full system update completed with warnings.'* ]] || return 1
		fi
	done
)

expect_success 'the force flag reaches the installers and survives a restart' test_force_flag_reaches_the_installers_and_survives_a_restart
expect_success 'full-update loads everything its install phase needs' test_full_update_loads_everything_its_install_phase_needs
expect_success 'operator-input components are never installed by full-update' test_operator_input_components_are_never_installed_by_full_update
expect_success 'full-update installs only components that probe as present' test_full_update_installs_only_components_that_probe_as_present
expect_success 'full-update leaves version upkeep to the update steps' test_full_update_leaves_version_upkeep_to_the_update_steps
expect_success 'an unverifiable component is reinstalled and said so' test_an_unverifiable_component_is_reinstalled_and_said_so
expect_success 'a probe that ran out of time is asked again before reinstalling' test_a_probe_that_ran_out_of_time_is_asked_again_before_reinstalling
expect_success 'components needing attention do not stop the update' test_components_needing_attention_do_not_stop_the_update
expect_success 'a failed update step does not skip Agentbot' test_a_failed_update_step_does_not_skip_agentbot
expect_success 'a failed update step is still reported without Agentbot' test_a_failed_update_step_is_reported_without_agentbot_too
expect_success 'a partial install is not reported as completed' test_a_partial_install_is_not_reported_as_completed
expect_success 'install runs between the repository gate and downstream updates' test_install_runs_between_the_repository_gate_and_downstream_updates
expect_success 'full-update runs Dotfiles, then one Agentbot full run' test_success_runs_dotfiles_then_agentbot_full
expect_success 'Dotfiles repository change restarts once and a second change stops' test_dotfiles_change_restarts_once_and_second_change_stops
expect_success 'the shell snapshot predates the repository step and survives a restart' test_the_shell_snapshot_predates_the_repository_step_and_survives_a_restart
expect_success 'Agentbot repository change stops with rerun guidance' test_agentbot_repository_change_stops_with_guidance
expect_success 'Agentbot failure status propagates unchanged' test_agentbot_failure_propagates_its_status
expect_success 'a missing agentbot is reported, not silently skipped' test_missing_agentbot_is_reported_not_ignored
test_full_update_module_set_is_closed_over_its_own_references() {
	# L3: the full-update loader is a hand-maintained list. It already missed
	# PKG_FILE, run_docker and menu_tty_cols once, and the apt components then
	# installed nothing while their probes still reported "installed".
	#
	# This does not hand-list the modules. It loads the real full-update set,
	# asks Bash which files that actually pulled in, scans those files for
	# functions this repository defines, and reports the ones nothing defines.
	# Adding a module widens the scan automatically.
	#
	# The set is not empty and is not expected to be. full-update deliberately
	# omits the menu, TUI and package-library layers, so loaded modules that
	# also serve interactive paths reference functions that are absent here.
	# Every one of those call sites must stay on a branch full-update never
	# takes. Pinning the set means a ninth crossing fails this test instead of
	# failing on a machine.
	local expected actual
	expected='menu_checkbox_run package_lib_render_components package_metadata_load toggle_component ui_clear ui_confirm_yes_no ui_print_header ui_print_plan_row'

	actual="$(
		set +u
		DOTFILES_DIR="$REPO_DIR"
		export DOTFILES_DIR
		DOTFILES_SOURCE_ONLY=1 source "$REPO_DIR/bin/bin/dotfiles" >/dev/null 2>&1
		dotfiles_load_command full-update >/dev/null 2>&1
		shopt -s extdebug

		defined="$(declare -F | awk '{print $3}')"
		files="$(for fn in $defined; do declare -F "$fn"; done | awk '{print $3}' | sort -u)"
		# Repository-defined function names, and the names the loaded files use.
		# Full-line comments are stripped so prose cannot trip the check.
		# The shared checkout is part of this repository's function universe
		# even though it is a separate repository: full-update loads from it.
		defs="$(grep -rhoE '^[A-Za-z_][A-Za-z0-9_]*\(\)' "$REPO_DIR/scripts" "$REPO_DIR/bin" "$DOTFILES_SHARED_LIB" 2>/dev/null | tr -d '()' | sort -u)"
		refs="$(sed 's/^[[:space:]]*#.*$//' $files 2>/dev/null | grep -ohE '\b[A-Za-z_][A-Za-z0-9_]*\b' | sort -u)"

		comm -12 <(printf '%s\n' "$defs") <(printf '%s\n' "$refs") | while read -r fn; do
			declare -F "$fn" >/dev/null 2>&1 || printf '%s\n' "$fn"
		done | sort -u | tr '\n' ' '
	)"
	actual="${actual% }"

	if [[ "$actual" != "$expected" ]]; then
		printf 'full-update module set references changed\n  expected: %s\n  actual:   %s\n' \
			"$expected" "$actual" >&2
		return 1
	fi
}

expect_success 'full-update resolves identity without printing it' test_full_update_resolves_identity_without_printing_it
test_full_update_without_agentbot_is_not_a_failure() (
	# Break caught on a fresh Ubuntu 26 machine that chose "Dotfiles only" at
	# the bootstrap prompt: the Dotfiles half completed in full, and the run
	# then ended on "Agentbot is not installed" and "Action failed (exit 127)".
	# Bootstrap offers that choice and closes by saying how to add Agentbot
	# later, so it is a supported state, not a broken one.
	local output_file="$TEST_HARNESS_ROOT/full-update-no-agentbot.out"
	local missing="$TEST_HARNESS_ROOT/no-such-agentbot"
	rm -rf -- "$missing"
	local rc=0
	(
		export FULL_UPDATE_EXPECTED_AGENTBOT_HOME="$missing"
		export PATH=/usr/bin:/bin
		_dotfiles_run_update() { :; }
		full_update_dotfiles_doctor() { printf '  doctor ran\n'; }
		full_update_run_agentbot() {
			printf 'agentbot phase must not run\n'
			return 1
		}
		NO_COLOR=1 cmd_full_update
	) >"$output_file" 2>&1 || rc=$?

	[[ "$rc" -eq 0 ]] || return 1
	grep -Fq 'Agentbot is not installed, so this run updated Dotfiles only.' "$output_file" || return 1
	grep -Fq "$missing" "$output_file" || return 1
	grep -Fq 'doctor ran' "$output_file" || return 1
	grep -Fq 'Dotfiles update completed.' "$output_file" || return 1
	! grep -Fq 'agentbot phase must not run' "$output_file" || return 1
	! grep -Fq 'Action failed' "$output_file"
)

test_full_update_still_fails_when_agentbot_is_installed_but_unreachable() (
	# The other half of the distinction: a checkout that exists but whose
	# launcher is not on PATH is broken, and must still be reported as such.
	local present="$TEST_HARNESS_ROOT/present-agentbot"
	mkdir -p -- "$present"
	local rc=0
	(
		export FULL_UPDATE_EXPECTED_AGENTBOT_HOME="$present"
		export PATH=/usr/bin:/bin
		full_update_agentbot_is_absent
	) && rc=1
	[[ "$rc" -eq 0 ]]
)

test_full_update_closes_on_what_each_section_spent() (
	# The longest command in the product, and the only one saying nothing
	# about where its time went while both halves it drives close on their own
	# summary.
	local output
	C_ORANGE='' C_RESET=''
	FULL_UPDATE_SECTION_SECONDS=()
	FULL_UPDATE_STARTED="$(($(timing_now_seconds) - 90))"
	_slow() { sleep 0; }
	_full_update_section Dotfiles _slow || return 1
	_full_update_section Agentbot _slow || return 1
	output="$(_full_update_print_timing)"

	# Every section, not a slowest-few: five of five is not a ranking.
	grep -Eq '^  Full update took [0-9]+m [0-9]{2}s\. Sections:$' <<<"$output" || return 1
	# Both sections recorded, whatever they measured.
	[[ -n "${FULL_UPDATE_SECTION_SECONDS['Dotfiles']+set}" ]] || return 1
	[[ -n "${FULL_UPDATE_SECTION_SECONDS['Agentbot']+set}" ]]
)

test_the_install_section_uses_the_installs_own_clock() (
	# Wrapping the install with a clock here starts before the sudo prompt, so
	# the section disagreed with the "Install took" line a few rows above it --
	# by however long the operator spent typing a password. 2m 04s printed,
	# 3m 17s recorded, one screen.
	FULL_UPDATE_SECTION_SECONDS=()
	full_update_install_applied_components() {
		DOTFILES_INSTALL_SECONDS=124
	}
	_full_update_dotfiles_install || return 1
	[[ "${FULL_UPDATE_SECTION_SECONDS['Dotfiles install']}" == 124 ]]
)

test_the_install_section_falls_back_to_its_own_clock() (
	# An install that publishes nothing -- an older checkout, or one that
	# stopped early -- still has to be timed.
	FULL_UPDATE_SECTION_SECONDS=()
	full_update_install_applied_components() { DOTFILES_INSTALL_SECONDS=''; }
	_full_update_dotfiles_install || return 1
	[[ "${FULL_UPDATE_SECTION_SECONDS['Dotfiles install']}" =~ ^[0-9]+$ ]]
)

test_password_wait_is_its_own_section() (
	# Time at the sudo prompt is the operator's, not the run's. It used to
	# land in "Dotfiles update" as the remainder: 7m 30s on a run whose steps
	# took 22 seconds.
	FULL_UPDATE_SECTION_SECONDS=()
	full_update_install_applied_components() {
		DOTFILES_INSTALL_SECONDS=13
		DOTFILES_PASSWORD_WAIT_SECONDS=417
	}
	_full_update_dotfiles_install || return 1
	[[ "${FULL_UPDATE_SECTION_SECONDS['Waiting for password']}" == 417 ]] || return 1
	_full_update_record_dotfiles_update "$(($(timing_now_seconds) - 452))"
	# 452 elapsed - 13 install - 417 waiting
	[[ "${FULL_UPDATE_SECTION_SECONDS['Dotfiles update']}" == 22 ]]
)

test_no_prompt_means_no_waiting_section() (
	# A cached sudo credential asks nothing, and a zero-second section is noise.
	FULL_UPDATE_SECTION_SECONDS=()
	full_update_install_applied_components() {
		DOTFILES_INSTALL_SECONDS=13
		DOTFILES_PASSWORD_WAIT_SECONDS=0
	}
	_full_update_dotfiles_install || return 1
	[[ -z "${FULL_UPDATE_SECTION_SECONDS['Waiting for password']+set}" ]]
)

test_a_section_keeps_the_status_it_wrapped() (
	# The clock must not swallow a failure: a section that fails still fails,
	# and is still recorded.
	local rc=0
	FULL_UPDATE_SECTION_SECONDS=()
	_failing() { return 7; }
	_full_update_section Agentbot _failing || rc=$?
	[[ "$rc" -eq 7 ]] || return 1
	[[ -n "${FULL_UPDATE_SECTION_SECONDS['Agentbot']+set}" ]]
)

test_agentbot_reports_its_two_halves_separately() (
	# `agentbot full` is one command from here, so its install and its update
	# could only be timed as one section -- while both halves print their own
	# timing on screen. Agentbot writes a line per stage to a file when asked.
	FULL_UPDATE_SECTION_SECONDS=()
	full_update_run_agentbot() {
		printf 'install 33\nupdate 41\n' >>"$AGENTBOT_TIMING_FILE"
		# The [info] lines are for someone running Agentbot directly.
		[[ "${AGENTBOT_QUIET:-}" == 1 ]] || return 1
	}
	_full_update_run_agentbot_timed || return 1

	[[ "${FULL_UPDATE_SECTION_SECONDS['Agentbot install']}" == 33 ]] || return 1
	[[ "${FULL_UPDATE_SECTION_SECONDS['Agentbot update']}" == 41 ]] || return 1
	[[ -z "${FULL_UPDATE_SECTION_SECONDS[Agentbot]+set}" ]]
)

test_an_agentbot_that_reports_nothing_is_still_one_section() (
	# An older checkout, or one mid-upgrade, does not know how to write the
	# file. The run still has to say how long it took.
	FULL_UPDATE_SECTION_SECONDS=()
	full_update_run_agentbot() { :; }
	_full_update_run_agentbot_timed || return 1

	[[ -n "${FULL_UPDATE_SECTION_SECONDS[Agentbot]+set}" ]] || return 1
	[[ -z "${FULL_UPDATE_SECTION_SECONDS['Agentbot install']+set}" ]]
)

test_a_failing_agentbot_keeps_its_status() (
	local rc=0
	FULL_UPDATE_SECTION_SECONDS=()
	full_update_run_agentbot() { return 7; }
	_full_update_run_agentbot_timed || rc=$?
	[[ "$rc" -eq 7 ]]
)

test_full_update_stops_when_local_work_blocks_the_update() (
	local events="$TEST_HARNESS_ROOT/full-update-blocked.events" rc=0
	: >"$events"
	_dotfiles_run_update() { return 3; }
	agentbot() { printf 'agentbot:%s\n' "$*" >>"$events"; }
	full_update_run_agentbot() { printf 'agentbot-run\n' >>"$events"; }
	cmd_full_update >"$TEST_HARNESS_ROOT/blocked.out" 2>&1 || rc=$?
	[[ "$rc" -ne 0 ]] || return 1
	[[ ! -s "$events" ]] || return 1
	grep -q 'Local changes' "$TEST_HARNESS_ROOT/blocked.out"
)

test_full_update_never_approves_replacing_local_work() (
	# Unattended, it may pull a behind checkout and carry on past an ahead one,
	# but stashing and resetting local work needs the operator (docs/updates.md).
	_dotfiles_approve_repo_update pull-behind 'Pull 1 commit(s) with --ff-only?' || return 1
	_dotfiles_approve_repo_update continue-ahead 'Continue?' || return 1
	! _dotfiles_approve_repo_update replace-local 'Back up local work and replace it?' 2>/dev/null
)

expect_success 'Agentbot reports its install and update separately' test_agentbot_reports_its_two_halves_separately
expect_success 'an Agentbot that reports nothing is still one section' test_an_agentbot_that_reports_nothing_is_still_one_section
expect_success 'a failing Agentbot keeps its status' test_a_failing_agentbot_keeps_its_status
expect_success 'full update closes on what each section spent' test_full_update_closes_on_what_each_section_spent
expect_success 'the install section uses the figure the install published' test_the_install_section_uses_the_installs_own_clock
expect_success 'the install section falls back to its own clock' test_the_install_section_falls_back_to_its_own_clock
expect_success 'a timed section keeps the status it wrapped' test_a_section_keeps_the_status_it_wrapped
expect_success 'time at the password prompt is its own section' test_password_wait_is_its_own_section
expect_success 'no prompt means no waiting section' test_no_prompt_means_no_waiting_section
expect_success 'full-update refuses an unexpected Agentbot checkout' test_full_update_refuses_unexpected_agentbot_checkout
expect_success 'postflight distinguishes healthy warning and error outcomes' test_postflight_distinguishes_warnings_errors_and_health
expect_success 'Agentbot warning output maps to the postflight warning state' test_agentbot_doctor_warning_output_maps_to_warning_state
expect_success 'the full-update module set is closed over its own references' test_full_update_module_set_is_closed_over_its_own_references
expect_success 'full update without Agentbot is not a failure' test_full_update_without_agentbot_is_not_a_failure
expect_success 'full update still fails when Agentbot is installed but unreachable' test_full_update_still_fails_when_agentbot_is_installed_but_unreachable
expect_success 'full update never approves replacing local work' test_full_update_never_approves_replacing_local_work
expect_success 'full update stops when local work blocks the update' test_full_update_stops_when_local_work_blocks_the_update

finish_tests
