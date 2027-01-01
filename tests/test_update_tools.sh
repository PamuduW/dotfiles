#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2034,SC2178,SC2313
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$TEST_DIR/.." && pwd)"
source "$TEST_DIR/lib/harness.sh"
test_harness_init
test_harness_report_init
source "$TEST_DIR/lib/update_test_fixture.sh"

test_downstream_executes_apt_first_then_every_managed_step() (
	local events="$TEST_HARNESS_ROOT/downstream.events"
	: >"$events"
	sudo() {
		if [[ "$*" == --version ]]; then
			printf 'Sudo version 1.9.17p2\n'
		else
			printf 'sudo:%s\n' "$*" >>"$events"
		fi
	}
	npm_available_version() { printf '12.0.2\n'; }
	_run_upgrade_step() {
		printf 'step:%s|%s|%s|%s\n' "$1" "$2" "$3" "${4:-}" >>"$events"
		UPGRADE_STEP_RESULT["$1"]=ok
	}

	_run_update_downstream >/dev/null || return 1
	[[ "$(sed -n '1p' "$events")" == 'sudo:apt-get update -qq' ]] || return 1
	grep -Fq 'step:apt packages|' "$events" || return 1
	grep -Fq 'step:Graphify CLI|' "$events" || return 1
	grep -Fq 'step:Boost CLI|' "$events" || return 1
	grep -Fq 'step:Node.js (nvm)|' "$events" || return 1
	grep -Fqx 'step:npm|npm install -g npm@12.0.2 --engine-strict --allow-remote=all|upgrade_npm|12.0.2' "$events" || return 1
	grep -Fq 'step:Go (asdf)|' "$events" || return 1
	grep -Fq 'step:Ubuntu Sans Mono fonts|' "$events"
)

# A failed step is a report about one tool, not a dead run: full-update reads
# this status to decide whether the phases queued behind the update still go.
test_a_failed_step_reports_partial_rather_than_plain_failure() (
	local rc=0
	sudo() { :; }
	npm_available_version() { printf '12.0.2\n'; }
	_run_upgrade_step() {
		if [[ "$1" == 'Boost CLI' ]]; then
			UPGRADE_STEP_RESULT["$1"]="$UPGRADE_RESULT_FAILED"
		else
			UPGRADE_STEP_RESULT["$1"]=ok
		fi
	}

	_run_update_downstream >/dev/null || rc=$?
	[[ "$rc" -eq "${DOTFILES_UPDATE_PARTIAL_RC:-4}" ]]
)

test_an_apt_refresh_failure_reports_partial_too() (
	local rc=0
	_run_apt_index_refresh() { return 1; }
	_run_upgrade_step() { UPGRADE_STEP_RESULT["$1"]=ok; }

	_run_update_downstream >/dev/null 2>&1 || rc=$?
	[[ "$rc" -eq "${DOTFILES_UPDATE_PARTIAL_RC:-4}" ]] || return 1
	[[ "${UPGRADE_STEP_RESULT['apt packages']}" == "$UPGRADE_RESULT_FAILED" ]]
)

test_update_rejects_the_retired_all_flag() (
	local events="$TEST_HARNESS_ROOT/downstream-all-flag.events"
	: >"$events"
	_dotfiles_run_update() { printf 'run:%s:%s\n' "$1" "$2" >>"$events"; }

	cmd_update >/dev/null || return 1
	! cmd_update --all >/dev/null 2>&1 || return 1
	[[ "$(<"$events")" == 'run:_dotfiles_confirm_repo_update:false' ]]
)

test_node_probe_uses_nvm_default_when_shell_path_is_stale() (
	_load_nvm() { :; }
	node() { printf 'v24.16.0\n'; }
	nvm() {
		if [[ "$1 ${2:-}" == 'version default' ]]; then
			printf 'v24.18.0\n'
			return 0
		fi
		return 1
	}

	[[ "$(node_installed_version)" == '24.18.0' ]]
)

test_npm_probe_reports_upgrade_current_and_missing_states() (
	local output npm_mode=upgrade
	_load_nvm() { :; }
	npm() {
		case "$*" in
		--version)
			[[ "$npm_mode" == current ]] && printf '12.0.1\n' || printf '11.16.0\n'
			;;
		'view npm version') printf '12.0.1\n' ;;
		*) return 97 ;;
		esac
	}

	output="$(check_npm || true)"
	[[ "$output" == 'npm|11.16.0|12.0.1|upgrade' ]] || return 1

	npm_mode=current
	output="$(check_npm || true)"
	[[ "$output" == 'npm|12.0.1|12.0.1|current' ]] || return 1

	unset -f npm
	command() {
		[[ "$*" == '-v npm' ]] && return 1
		builtin command "$@"
	}
	output="$(check_npm || true)"
	[[ "$output" == 'npm|not installed|—|skip' ]]
)

test_npm_version_reached_requires_a_safe_equal_or_newer_version() (
	local installed=12.0.2
	npm_installed_version() { printf '%s\n' "$installed"; }

	npm_version_reached 12.0.2 || return 1
	installed=12.1.0
	npm_version_reached 12.0.2 || return 1
	installed=12.0.1
	! npm_version_reached 12.0.2 || return 1
	installed="$NOT_INSTALLED"
	! npm_version_reached 12.0.2 || return 1
	installed=garbage
	! npm_version_reached 12.0.2 || return 1
	! npm_version_reached 'latest;touch /tmp/nope'
)

test_npm_upgrade_scenario_matrix() (
	_npm_is_nvm_managed() { return 0; }
	local scenario expected_result expected_fallback scenario_nvm_rc scenario_nvm_sets_version
	local scenario_install_rc scenario_install_sets_version installed calls rc
	local -a cases=(
		'verified-nvm|success|no|0|yes|97|no'
		'false-nvm-success|success|yes|0|no|0|yes'
		'nvm-failure-recovery|success|yes|23|no|0|yes'
		'fallback-command-failure|failure|yes|0|no|24|no'
		'fallback-stale-version|failure|yes|0|no|0|no'
	)

	local scenario_row
	for scenario_row in "${cases[@]}"; do
		IFS='|' read -r scenario expected_result expected_fallback scenario_nvm_rc \
			scenario_nvm_sets_version scenario_install_rc scenario_install_sets_version <<<"$scenario_row"
		installed=12.0.1
		calls="$TEST_HARNESS_ROOT/npm-${scenario}.calls"
		: >"$calls"
		_load_nvm() { :; }
		nvm() {
			printf 'nvm:%s\n' "$*" >>"$calls"
			[[ "$scenario_nvm_sets_version" == yes ]] && installed=12.0.2
			return "$scenario_nvm_rc"
		}
		npm() {
			case "$*" in
			--version) printf '%s\n' "$installed" ;;
			'install -g npm@12.0.2 --engine-strict --allow-remote=all')
				printf 'npm:%s\n' "$*" >>"$calls"
				[[ "$scenario_install_sets_version" == yes ]] && installed=12.0.2
				return "$scenario_install_rc"
				;;
			*) return 97 ;;
			esac
		}

		if upgrade_npm 12.0.2; then rc=0; else rc=$?; fi
		if [[ "$expected_result" == success ]]; then
			[[ "$rc" -eq 0 ]] || {
				printf 'scenario failed: %s\n' "$scenario"
				return 1
			}
		else
			[[ "$rc" -ne 0 ]] || {
				printf 'scenario unexpectedly passed: %s\n' "$scenario"
				return 1
			}
		fi
		grep -Fqx 'nvm:install-latest-npm' "$calls" || return 1
		if [[ "$expected_fallback" == yes ]]; then
			grep -Fqx 'npm:install -g npm@12.0.2 --engine-strict --allow-remote=all' "$calls" || return 1
		else
			! grep -Fq 'npm:install' "$calls" || return 1
		fi
	done
)

test_npm_upgrade_skips_commands_when_already_current() (
	_npm_is_nvm_managed() { return 0; }
	local installed=12.0.2 calls="$TEST_HARNESS_ROOT/npm-current.calls"
	: >"$calls"
	_load_nvm() { :; }
	nvm() {
		printf 'nvm:%s\n' "$*" >>"$calls"
		return 97
	}
	npm() {
		case "$*" in
		--version) printf '%s\n' "$installed" ;;
		*)
			printf 'npm:%s\n' "$*" >>"$calls"
			return 97
			;;
		esac
	}

	upgrade_npm 12.0.2 || return 1
	[[ ! -s "$calls" ]]
)

test_npm_failed_postcheck_sets_retryable_failed_step() (
	_npm_is_nvm_managed() { return 0; }
	local installed=12.0.1 output="$TEST_HARNESS_ROOT/npm-failed-step.output"
	_load_nvm() { :; }
	nvm() { return 0; }
	npm() {
		case "$*" in
		--version) printf '%s\n' "$installed" ;;
		'install -g npm@12.0.2 --engine-strict --allow-remote=all') return 0 ;;
		*) return 97 ;;
		esac
	}
	C_BOLD='' C_YELLOW='' C_RED=$'\033[31m' C_RESET=$'\033[0m'

	_run_upgrade_step 'npm' 'npm install -g npm@12.0.2 --engine-strict --allow-remote=all' upgrade_npm 12.0.2 >"$output" 2>&1
	[[ "${UPGRADE_STEP_RESULT[npm]}" == failed ]] || return 1
	grep -Fq 'retry manually: npm install -g npm@12.0.2 --engine-strict --allow-remote=all' "$output"
)

test_unverifiable_cli_probes_label_latest_unchecked() (
	local output
	agent() { [[ "$1" == --version ]] && printf '2026.07.23-e383d2b\n'; }
	claude() { [[ "$1" == --version ]] && printf '2.1.220 (Claude Code)\n'; }

	output="$(check_cursor_cli || true)"
	[[ "$output" == 'Cursor CLI|2026.07.23-e383d2b|—|unknown' ]] || return 1
	output="$(check_claude_cli || true)"
	[[ "$output" == 'Claude CLI|2.1.220 (Claude Code)|—|unknown' ]]
)

test_codex_probe_reports_ownership_and_release_states() (
	local fixture_state fixture_installed fixture_available expected
	codex_cli_install_state() { printf '%s\n' "$fixture_state"; }
	codex_installed_version() { printf '%s\n' "$fixture_installed"; }
	codex_available_version() { printf '%s\n' "$fixture_available"; }

	while IFS='|' read -r fixture_state fixture_installed fixture_available expected; do
		[[ "$(check_codex_cli || true)" == "$expected" ]] || return 1
	done <<'EOF'
standalone|codex-cli 0.149.1|0.150.0|Codex CLI|codex-cli 0.149.1|0.150.0|upgrade
standalone|codex-cli 0.150.0|0.150.0|Codex CLI|codex-cli 0.150.0|0.150.0|current
standalone|codex-cli 0.150.0|—|Codex CLI|codex-cli 0.150.0|—|unknown
absent|ignored|ignored|Codex CLI|not installed|—|skip
external|ignored|ignored|Codex CLI|external installation|—|external
standalone-shadowed|ignored|ignored|Codex CLI|standalone shadowed|—|external
EOF
)

test_codex_update_application_preserves_ownership_and_result_truth() (
	local fixture_state before_version after_version sync_rc=0 sync_calls=0 output rc
	local output_file="$TEST_HARNESS_ROOT/codex-update.output"
	local label='Codex CLI'
	codex_cli_install_state() { printf '%s\n' "$fixture_state"; }
	codex_available_version() { printf '%s\n' '—'; }
	codex_installed_version() {
		if [[ "$sync_calls" -eq 0 ]]; then printf '%s\n' "$before_version"; else printf '%s\n' "$after_version"; fi
	}
	codex_sync_standalone() {
		sync_calls=$((sync_calls + 1))
		return "$sync_rc"
	}

	fixture_state=standalone
	before_version='codex-cli 0.149.1'
	after_version='codex-cli 0.150.0'
	upgrade_codex_cli >"$output_file" 2>&1 || return 1
	[[ "$sync_calls" -eq 1 && "$UPGRADE_STEP_ACTIVE_RESULT" == updated ]] || return 1

	sync_calls=0
	before_version='codex-cli 0.150.0'
	after_version="$before_version"
	upgrade_codex_cli >"$output_file" 2>&1 || return 1
	[[ "$sync_calls" -eq 1 && "$UPGRADE_STEP_ACTIVE_RESULT" == checked-no-change ]] || return 1

	for fixture_state in absent external standalone-shadowed; do
		sync_calls=0
		upgrade_codex_cli >"$output_file" 2>&1 || return 1
		output="$(<"$output_file")"
		[[ "$sync_calls" -eq 0 && "$UPGRADE_STEP_ACTIVE_RESULT" == skipped ]] || return 1
		if [[ "$fixture_state" != absent ]]; then
			[[ "$output" == *'README.md#codex-cli-migration'* ]] || return 1
		fi
	done

	fixture_state=standalone
	sync_calls=0
	sync_rc=33
	rc=0
	_run_upgrade_step 'Codex CLI' 'dotfiles update' upgrade_codex_cli >"$output_file" 2>&1 || rc=$?
	output="$(<"$output_file")"
	[[ "$rc" -eq 0 && "${UPGRADE_STEP_RESULT[$label]}" == failed ]] || return 1
	[[ "$output" == *'retry manually: dotfiles update'* ]]
)

test_codex_current_release_skips_a_failing_installer() (
	local fixture_installed fixture_available sync_calls=0 output="$TEST_HARNESS_ROOT/codex-current.output"
	codex_cli_install_state() { printf 'standalone\n'; }
	codex_installed_version() { printf 'codex-cli %s\n' "$fixture_installed"; }
	codex_available_version() { printf '%s\n' "$fixture_available"; }
	codex_sync_standalone() {
		sync_calls=$((sync_calls + 1))
		return 22
	}
	while IFS='|' read -r fixture_installed fixture_available; do
		sync_calls=0
		upgrade_codex_cli >"$output" 2>&1 || return 1
		[[ "$sync_calls" -eq 0 && "$UPGRADE_STEP_ACTIVE_RESULT" == already-current ]] || return 1
		grep -Fq 'already up to date' "$output" || return 1
	done <<'EOF'
0.164.0|0.164.0
0.165.0|0.164.0
0.165.0-alpha.1|0.164.0
EOF
)

test_codex_verified_upgrade_checks_the_resulting_version() (
	local fixture_after calls=0 rc=0 expected_rc output="$TEST_HARNESS_ROOT/codex-target.output"
	codex_cli_install_state() { printf 'standalone\n'; }
	codex_installed_version() {
		if [[ "$calls" -eq 0 ]]; then printf 'codex-cli 0.164.0\n'; else printf '%s\n' "$fixture_after"; fi
	}
	codex_available_version() { printf '0.165.0\n'; }
	codex_sync_standalone() { calls=$((calls + 1)); }
	while IFS='|' read -r fixture_after expected_rc; do
		calls=0 rc=0
		upgrade_codex_cli >"$output" 2>&1 || rc=$?
		[[ "$rc" -eq "$expected_rc" && "$calls" -eq 1 ]] || return 1
		if [[ "$rc" -eq 0 ]]; then
			[[ "$UPGRADE_STEP_ACTIVE_RESULT" == updated ]] || return 1
		else
			grep -Fq '0.165.0' "$output" || return 1
		fi
	done <<'EOF'
codex-cli 0.164.0|1
codex-cli 0.165.0|0
codex-cli 0.166.0|0
installed|1
EOF
)

test_codex_retry_registry_uses_dotfiles_update() {
	[[ "${UPDATE_STEP_RETRY[codex]}" == 'dotfiles update' ]]
}

test_graphify_probe_reports_uv_owned_and_external_states() (
	local output
	graphify() { [[ "$1" == --version ]] && printf 'graphify 1.2.3\n'; }
	uv() {
		case "$*" in
		'tool list') printf '%s\n' 'graphifyy v1.2.3' ;;
		*) return 97 ;;
		esac
	}
	output="$(check_graphify_cli || true)"
	[[ "$output" == 'Graphify CLI|graphify 1.2.3|—|unknown' ]] || return 1

	uv() {
		[[ "$*" == 'tool list' ]] && printf '%s\n' 'other-tool v1.0.0'
	}
	output="$(check_graphify_cli || true)"
	[[ "$output" == 'Graphify CLI|graphify 1.2.3|—|external' ]]
)

test_graphify_probe_skips_when_not_installed() (
	local output
	graphify_command() { return 1; }
	output="$(check_graphify_cli || true)"
	[[ "$output" == 'Graphify CLI|not installed|—|skip' ]]
)

test_boost_probe_reports_managed_external_and_absent_states() (
	declare -F check_boost_cli >/dev/null || return 1
	local output
	boost_command() { printf '%s\n' "$HOME/.local/bin/boost"; }
	boost_installed_version() { printf 'boost v0.12.6\n'; }
	boost_cli_is_dotfiles_owned() { return 0; }
	output="$(check_boost_cli || true)"
	[[ "$output" == 'Boost CLI|boost v0.12.6|—|unknown' ]] || return 1

	boost_cli_is_dotfiles_owned() { return 1; }
	output="$(check_boost_cli || true)"
	[[ "$output" == 'Boost CLI|boost v0.12.6|—|external' ]] || return 1

	boost_command() { return 1; }
	boost_installed_version() { printf 'not installed\n'; }
	output="$(check_boost_cli || true)"
	[[ "$output" == 'Boost CLI|not installed|—|skip' ]]
)

test_boost_update_reconciles_only_dotfiles_owned_binary() (
	declare -F upgrade_boost_cli >/dev/null || return 1
	local calls="$TEST_HARNESS_ROOT/boost-update.calls"
	: >"$calls"
	boost_command() { printf '%s\n' "$HOME/.local/bin/boost"; }
	boost_installed_version() { printf 'boost v0.12.5\n'; }
	boost_installed_tag() { printf 'v0.12.5\n'; }
	boost_cli_is_dotfiles_owned() { return 0; }
	boost_platform() { printf 'linux-amd64\n'; }
	boost_latest_release_metadata() { printf 'v0.12.7\n%s\n' 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'; }
	boost_install_release() { printf 'install:%s:%s\n' "$1" "$2" >>"$calls"; }

	upgrade_boost_cli >/dev/null
	[[ "$(<"$calls")" == 'install:v0.12.7:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' ]] || return 1

	: >"$calls"
	boost_cli_is_dotfiles_owned() { return 1; }
	upgrade_boost_cli >/dev/null
	[[ ! -s "$calls" ]]
)

test_graphify_upgrade_uses_uv_tool_upgrade() (
	local output calls="$TEST_HARNESS_ROOT/graphify-upgrade.calls"
	local release="$TEST_HARNESS_ROOT/graphify-upgrade.version"
	: >"$calls"
	printf 'graphify 1.2.3\n' >"$release"
	graphify() { [[ "$1" == --version ]] && cat "$release"; }
	agentbot() {
		printf 'agentbot:%s\n' "$*" >>"$calls"
		return 97
	}
	uv() {
		printf 'uv:%s\n' "$*" >>"$calls"
		case "$*" in
		'tool list') printf '%s\n' 'graphifyy v1.2.3' ;;
		'tool upgrade --no-python-downloads graphifyy') printf 'graphify 1.2.4\n' >"$release" ;;
		*) return 97 ;;
		esac
	}
	upgrade_result_set() { printf 'result:%s\n' "$1" >>"$calls"; }
	output="$(upgrade_graphify_cli)" || return 1
	grep -Fqx 'uv:tool upgrade --no-python-downloads graphifyy' "$calls" || return 1
	! grep -Fq 'agentbot:' "$calls" || return 1
	# A new release is an update, not "checked/no change".
	grep -Fq '[OK] Graphify CLI updated (graphify 1.2.3 -> graphify 1.2.4)' <<<"$output" || return 1
	grep -Fq "run 'agentbot update' to refresh its skill" <<<"$output" || return 1
	grep -Fqx 'result:updated' "$calls"
)

test_graphify_upgrade_with_nothing_new_is_already_current() (
	local output calls="$TEST_HARNESS_ROOT/graphify-current.calls"
	: >"$calls"
	graphify() { [[ "$1" == --version ]] && printf 'graphify 1.2.3\n'; }
	uv() {
		case "$*" in
		'tool list') printf '%s\n' 'graphifyy v1.2.3' ;;
		'tool upgrade --no-python-downloads graphifyy') return 0 ;;
		*) return 97 ;;
		esac
	}
	upgrade_result_set() { printf 'result:%s\n' "$1" >>"$calls"; }
	output="$(upgrade_graphify_cli)" || return 1
	grep -Fq 'Graphify CLI already current (graphify 1.2.3)' <<<"$output" || return 1
	grep -Fqx 'result:already-current' "$calls"
)

test_graphify_upgrade_retries_with_system_certs_after_failure() (
	local output calls="$TEST_HARNESS_ROOT/graphify-system-certs.calls"
	: >"$calls"
	graphify() { [[ "$1" == --version ]] && printf 'graphify 1.2.3\n'; }
	uv() {
		printf 'uv:%s\n' "$*" >>"$calls"
		case "$*" in
		'tool list') printf '%s\n' 'graphifyy v1.2.3' ;;
		'tool upgrade --no-python-downloads graphifyy') return 23 ;;
		'tool upgrade --no-python-downloads graphifyy --system-certs') return 0 ;;
		*) return 97 ;;
		esac
	}
	output="$(upgrade_graphify_cli)" || return 1
	[[ "$(sed -n '2p' "$calls")" == 'uv:tool upgrade --no-python-downloads graphifyy' ]] || return 1
	[[ "$(sed -n '3p' "$calls")" == 'uv:tool upgrade --no-python-downloads graphifyy --system-certs' ]] || return 1
	[[ "$(wc -l <"$calls")" -eq 3 ]] || return 1
	grep -Fq 'Graphify CLI already current' <<<"$output"
)

test_graphify_first_attempt_error_is_quiet_when_the_retry_works() (
	local output
	graphify() { [[ "$1" == --version ]] && printf 'graphify 1.2.3\n'; }
	uv() {
		case "$*" in
		'tool list') printf '%s\n' 'graphifyy v1.2.3' ;;
		'tool upgrade --no-python-downloads graphifyy')
			echo 'invalid peer certificate: UnknownIssuer' >&2
			return 2
			;;
		'tool upgrade --no-python-downloads graphifyy --system-certs') return 0 ;;
		*) return 97 ;;
		esac
	}
	output="$(upgrade_graphify_cli 2>&1)" || return 1
	[[ "$output" != *UnknownIssuer* && "$output" != *'Error during'* ]]
)

test_graphify_upgrade_failure_has_copyable_retry_command() (
	local output calls="$TEST_HARNESS_ROOT/graphify-failure.calls"
	: >"$calls"
	graphify() { [[ "$1" == --version ]] && printf 'graphify 1.2.3\n'; }
	uv() {
		printf 'uv:%s\n' "$*" >>"$calls"
		case "$*" in
		'tool list') printf '%s\n' 'graphifyy v1.2.3' ;;
		'tool upgrade --no-python-downloads graphifyy') return 23 ;;
		*) return 97 ;;
		esac
	}
	C_RED=$'\033[31m' C_RESET=$'\033[0m'
	output="$(_run_upgrade_step 'Graphify CLI' 'uv tool upgrade --no-python-downloads graphifyy' upgrade_graphify_cli 2>&1)"
	grep -Fqx 'uv:tool upgrade --no-python-downloads graphifyy' "$calls"
	grep -Fq 'retry manually: uv tool upgrade --no-python-downloads graphifyy' <<<"$output" || return 1
	! grep -Fq "Agentbot's Graphify integration" <<<"$output"
)

test_upgrade_step_marks_failures_in_red_with_retry_command() (
	local output
	unset NO_COLOR
	export FORCE_COLOR=1
	colors_clear_palette
	_failing_probe() { return 7; }

	output="$(_run_upgrade_step 'probe' 'probe --retry' _failing_probe 2>&1)"
	grep -Fq $'\033[31m>> FAILED (exit 7) — retry manually: probe --retry <<\033[0m' <<<"$output"
)

test_upgrade_step_respects_no_color_with_retry_command() (
	local output
	export NO_COLOR=1 FORCE_COLOR=1
	colors_set_palette
	_failing_probe() { return 7; }

	output="$(_run_upgrade_step 'probe' 'probe --retry' _failing_probe 2>&1)"
	grep -Fq '>> FAILED (exit 7) — retry manually: probe --retry <<' <<<"$output" || return 1
	[[ "$output" != *$'\033['* ]]
)

test_upgrade_step_omits_failure_marker_after_success() (
	local output
	C_BOLD='' C_YELLOW='' C_RED=$'\033[31m' C_RESET=$'\033[0m'
	_successful_probe() { printf 'probe ok\n'; }

	output="$(_run_upgrade_step 'probe' 'probe --retry' _successful_probe 2>&1)"
	grep -Fq 'probe ok' <<<"$output" || return 1
	! grep -Fq '>> FAILED' <<<"$output"
)

test_node_upgrade_reports_observed_version_changes() (
	local fixture_before fixture_after expected result
	_load_nvm() { :; }
	_run_quiet_command() {
		shift
		"$@"
	}
	upgrade_result_set() { result="$1"; }
	for scenario in changed same; do
		fixture_before=24.22.1
		fixture_after=26.13.0
		expected=updated
		if [[ "$scenario" == same ]]; then
			fixture_before="$fixture_after"
			expected=checked-no-change
		fi
		printf '%s\n' "$fixture_before" >"$TEST_HARNESS_ROOT/node-version"
		node_installed_version() { cat "$TEST_HARNESS_ROOT/node-version"; }
		node() { printf 'v%s\n' "$(node_installed_version)"; }
		npm() { echo 12.2.3; }
		npx() { echo 12.2.3; }
		nvm() {
			if [[ "$1" == version ]]; then node; fi
			if [[ "$1" == install ]]; then printf '%s\n' "$fixture_after" >"$TEST_HARNESS_ROOT/node-version"; fi
		}
		result=''
		upgrade_node >/dev/null || return 1
		[[ "$result" == "$expected" ]] || return 1
	done
)

test_node_upgrade_stops_when_nvm_install_fails() (
	local calls="$TEST_HARNESS_ROOT/node-upgrade.calls"
	: >"$calls"
	_load_nvm() { :; }
	nvm() {
		if [[ "$*" == 'version default' ]]; then
			printf 'v24.1.0\n'; return
		fi
		printf 'nvm:%s\n' "$*" >>"$calls"
		[[ "$1" != install ]]
	}

	if upgrade_node; then
		return 1
	fi
	grep -Fqx 'nvm:install --lts' "$calls" || return 1
	! grep -Fq 'nvm:alias' "$calls"
)

test_go_upgrade_stops_when_asdf_install_fails() (
	local calls="$TEST_HARNESS_ROOT/go-upgrade.calls"
	: >"$calls"
	asdf() {
		if [[ "$*" == 'current golang' ]]; then
			printf 'golang 1.25.0 %s true\n' "$HOME/.tool-versions"; return
		fi
		printf 'asdf:%s\n' "$*" >>"$calls"
		[[ "$1" != install ]]
	}

	if upgrade_go; then
		return 1
	fi
	grep -Fqx 'asdf:install golang latest' "$calls" || return 1
	! grep -Eq '^asdf:(set|reshim)' "$calls"
)

test_go_reads_asdf_from_where_the_installer_put_it() (
	# Break caught: the bootstrap installs Go through asdf, then runs the update
	# in a new process whose PATH predates the stowed .bashrc. The update
	# reported "Go (asdf) | not installed" and skipped the upgrade one screen
	# after the install reported go1.27.1 installed.
	local home="$TEST_HARNESS_ROOT/asdf-home"
	rm -rf -- "$home"
	mkdir -p -- "$home/.asdf/bin" "$home/.asdf/shims"
	cat >"$home/.asdf/bin/asdf" <<'EOF'
#!/usr/bin/env bash
case "$1 $2" in
'current golang') printf 'golang 1.27.1 %s\n' "$HOME/.tool-versions" ;;
'latest golang') printf '1.27.1\n' ;;
esac
EOF
	chmod +x -- "$home/.asdf/bin/asdf"

	local output
	# PATH stripped: the machine running the suite may have its own asdf, and
	# finding that one would prove nothing about the fallback.
	output="$(HOME="$home" ASDF_DIR="$home/.asdf" PATH=/usr/bin:/bin bash -c '
		source "$1"
		NOT_INSTALLED="not installed"
		go_installed_version
	' _ "$REPO_DIR/scripts/lib/updates/runtimes.sh")" || return 1
	[[ "$output" == '1.27.1' ]] || return 1

	# No checkout, no claim: an absent asdf is still reported as absent, and
	# PATH holds nothing at all so a system `go` cannot answer for it either.
	local empty="$TEST_HARNESS_ROOT/asdf-absent"
	rm -rf -- "$empty"
	mkdir -p -- "$empty/bin"
	# Absolute interpreter: PATH is deliberately empty of everything.
	output="$(HOME="$empty" ASDF_DIR="$empty/.asdf" PATH="$empty/bin" /bin/bash -c '
		source "$1"
		NOT_INSTALLED="not installed"
		go_installed_version
	' _ "$REPO_DIR/scripts/lib/updates/runtimes.sh")" || return 1
	[[ "$output" == 'not installed' ]]
)

test_cursor_update_falls_back_to_official_installer() (
	local calls="$TEST_HARNESS_ROOT/cursor-update.calls" output="$TEST_HARNESS_ROOT/cursor-update.output" label='Cursor CLI'
	: >"$calls"
	C_RED=$'\033[31m' C_RESET=$'\033[0m'
	export C_RED C_RESET
	agent() {
		printf 'agent:%s\n' "$*" >>"$calls"
		return 7
	}
	curl() {
		printf 'curl:%s\n' "$*" >>"$calls"
		local output_file='' previous='' argument
		for argument in "$@"; do
			[[ "$previous" == -o ]] && output_file="$argument"
			previous="$argument"
		done
		printf '%s\n' 'printf "official-installer\n"' >"$output_file"
	}

	export DOTFILES_NO_PROGRESS_ANIMATION=1
	if ! _run_upgrade_step 'Cursor CLI' 'dotfiles update' upgrade_cursor_cli >"$output" 2>&1; then
		return 1
	fi
	# The channel also keeps Cursor from moving this machine to Grok Build.
	grep -Fqx 'agent:update --channel cursor' "$calls" || return 1
	grep -Fq 'curl:-fsSL --proto =https --tlsv1.2 -o ' "$calls" || return 1
	grep -Fq ' https://cursor.com/install' "$calls" || return 1
	# The vendor installer's own narration is captured like every other install
	# step's; the run says what it did on either side of it.
	! grep -Fqx 'official-installer' "$output" || return 1
	[[ "${UPGRADE_STEP_RESULT[$label]:-}" == recovered ]] || return 1
	grep -Fq 'self-update failed (exit 7); retrying with the official installer' "$output" || return 1
	grep -Fq 'Cursor CLI reinstalled' "$output" || return 1
	! grep -Fq '>> FAILED' "$output"
)

# On a machine that moved to Grok Build, `agent` is Grok's: the channel option
# would move it back, and Cursor's installer would replace the command.
test_a_switch_to_grok_build_is_left_alone() (
	local kind machine calls result
	for kind in link record; do
		machine="$TEST_HARNESS_ROOT/grok-$kind"
		calls="$machine/calls"
		mkdir -p -- "$machine/home/.local/bin" "$machine/home/.grok/bin" "$machine/home/.cursor"
		: >"$calls"
		printf '#!/bin/sh\nprintf "agent:%%s\\n" "$*" >>"%s"\n' "$calls" >"$machine/home/.grok/bin/agent-host"
		chmod +x -- "$machine/home/.grok/bin/agent-host"
		if [[ "$kind" == link ]]; then
			ln -s "$machine/home/.grok/bin/agent-host" "$machine/home/.local/bin/agent"
		else
			cp -- "$machine/home/.grok/bin/agent-host" "$machine/home/.local/bin/agent"
			printf '{"state":"pending"}\n' >"$machine/home/.cursor/grok-switch.json"
		fi
		result="$(
			unset CURSOR_CONFIG_DIR XDG_CONFIG_HOME
			export HOME="$machine/home" PATH="$machine/home/.local/bin:/usr/bin:/bin"
			export DOTFILES_NO_PROGRESS_ANIMATION=1 DOTFILES_FORCE_INSTALL=1
			source "$REPO_DIR/scripts/lib/installers/cli_tools.sh"
			run_vendor_shell_installer() { printf 'installer\n' >>"$calls"; }
			skip_unless_forced() { return 1; }
			_run_upgrade_step 'Cursor CLI' 'dotfiles update' upgrade_cursor_cli >"$machine/output" 2>&1 || exit 1
			install_cursor_cli >>"$machine/output" 2>&1 || exit 1
			printf '%s' "${UPGRADE_STEP_RESULT['Cursor CLI']:-}"
		)" || return 1
		[[ "$result" == skipped && ! -s "$calls" ]] || return 1
		[[ "$(grep -Fc 'Grok Build' "$machine/output")" -eq 2 ]] || return 1
	done
)

test_a_self_update_is_reported_by_its_versions() (
	# 2026-09-29: the summary said "checked/no change" for a run that had just
	# moved the Cursor CLI and Boost to new releases.
	local label='Cursor CLI' version_file="$TEST_HARNESS_ROOT/cursor-version"
	printf '2026.09.26\n' >"$version_file"
	export DOTFILES_NO_PROGRESS_ANIMATION=1
	tool_resolve() { printf 'agent\n'; }
	agent() { printf '2026.09.28\n' >"$version_file"; }
	cursor_installed_version() { cat "$version_file"; }
	_run_upgrade_step 'Cursor CLI' 'dotfiles update' upgrade_cursor_cli >/dev/null 2>&1 || return 1
	[[ "${UPGRADE_STEP_RESULT[$label]:-}" == updated ]] || return 1
	_run_upgrade_step 'Cursor CLI' 'dotfiles update' upgrade_cursor_cli >/dev/null 2>&1 || return 1
	[[ "${UPGRADE_STEP_RESULT[$label]:-}" == already-current ]] || return 1

	local tag_file="$TEST_HARNESS_ROOT/boost-tag"
	printf 'v0.13.28\n' >"$tag_file"
	boost_command() { printf '%s\n' "$HOME/.local/bin/boost"; }
	boost_cli_is_dotfiles_owned() { return 0; }
	boost_installed_tag() { cat "$tag_file"; }
	boost_sync_latest_release() { printf 'v0.13.30\n' >"$tag_file"; }
	_run_upgrade_step 'Boost CLI' 'dotfiles update' upgrade_boost_cli >/dev/null 2>&1 || return 1
	[[ "${UPGRADE_STEP_RESULT['Boost CLI']:-}" == updated ]]
)

test_a_windows_cursor_is_never_executed() (
	# Break caught: the update resolved `cursor` with a bare `command -v`, which
	# under appendWindowsPath is the Windows editor, and then ran
	# "<Windows Cursor> update" -- launching the IDE on the operator's desktop
	# mid-install. `cursor` is the editor launcher and is never the CLI.
	local machine="$TEST_HARNESS_ROOT/windows-cursor"
	local calls="$machine/calls" output="$machine/output" label='Cursor CLI'
	local win_bin="$machine/mnt/c/cursor/bin"
	mkdir -p -- "$win_bin" "$machine/home"
	: >"$calls"
	printf '#!/usr/bin/env bash\nprintf "launched-ide:%%s\\n" "$*" >>"%s"\n' "$calls" >"$win_bin/cursor"
	chmod +x -- "$win_bin/cursor"

	local result
	result="$(
		export HOME="$machine/home"
		# A fixed PATH, not an extended one: the developer's own machine may
		# carry a real Cursor CLI, and this test is about what happens when the
		# only thing that answers to a Cursor name is the Windows editor.
		export PATH="$win_bin:/usr/bin:/bin"
		export DOTFILES_WINDOWS_MOUNT_ROOT="$machine/mnt"
		export DOTFILES_NO_PROGRESS_ANIMATION=1
		run_vendor_shell_installer() { printf 'fallback\n' >>"$calls"; }
		_run_upgrade_step 'Cursor CLI' 'dotfiles update' upgrade_cursor_cli >"$output" 2>&1
		printf '%s' "${UPGRADE_STEP_RESULT[$label]:-}"
	)" || return 1

	# Nothing was executed and nothing was reinstalled: with no Linux CLI
	# present the honest outcome is "not installed".
	[[ ! -s "$calls" ]] || return 1
	[[ "$result" == skipped ]] || return 1
	grep -Fq 'Cursor CLI not installed' "$output"
)

test_the_apt_upgrade_is_quiet_and_reported_as_updated() (
	# Break caught: the upgrade ran apt-get raw, so a 140-package run printed
	# several hundred lines of dpkg unpacking and buried every other phase --
	# and then reported "checked/no change" for it.
	local machine="$TEST_HARNESS_ROOT/apt-quiet"
	local output="$machine/output"
	mkdir -p -- "$machine"

	local result
	result="$(
		export DOTFILES_NO_PROGRESS_ANIMATION=1
		apt_upgradable_count() { printf '140\n'; }
		sudo() { printf 'DPKG-NOISE\n'; }
		_update_apt_packages >"$output" 2>&1
		printf '%s' "$UPGRADE_STEP_ACTIVE_RESULT"
	)" || return 1

	# The dpkg output is captured, not printed; the count is what the operator
	# is told, so a hidden upgrade is still an announced one.
	! grep -Fq 'DPKG-NOISE' "$output" || return 1
	grep -Fq 'Apply 140 package upgrade(s)' "$output" || return 1
	grep -Fq 'Upgraded 140 package(s)' "$output" || return 1
	[[ "$result" == updated ]]
)

test_a_failed_apt_upgrade_still_shows_its_output() (
	# Quiet on success only: a failure that swallowed its own diagnostics would
	# be worse than the noise.
	local machine="$TEST_HARNESS_ROOT/apt-loud"
	local output="$machine/output"
	mkdir -p -- "$machine"

	local rc=0
	(
		apt_upgradable_count() { printf '3\n'; }
		sudo() {
			printf 'E: could not resolve archive.ubuntu.com\n'
			return 100
		}
		_update_apt_packages >"$output" 2>&1
	) || rc=$?

	[[ "$rc" -ne 0 ]] || return 1
	grep -Fq 'could not resolve archive.ubuntu.com' "$output"
)

test_every_upgrade_step_says_something() (
	# Break caught: capturing the Codex installer's narration left its update
	# section as a heading with nothing under it, which reads as a step that
	# died. A step that prints nothing is indistinguishable from one that hung.
	local machine="$TEST_HARNESS_ROOT/codex-speaks"
	local output="$machine/output"
	mkdir -p -- "$machine"

	local result
	result="$(
		codex_cli_install_state() { printf 'standalone\n'; }
		codex_installed_version() { printf 'codex-cli 0.153.4\n'; }
		codex_available_version() { printf '%s\n' '—'; }
		codex_sync_standalone() { printf 'VENDOR-NARRATION\n'; }
		upgrade_codex_cli >"$output" 2>&1
		printf '%s' "$UPGRADE_STEP_ACTIVE_RESULT"
	)" || return 1

	[[ -s "$output" ]] || return 1
	grep -Fq 'already up to date (codex-cli 0.153.4)' "$output" || return 1
	[[ "$result" == checked-no-change ]] || return 1

	# The apt step is silent precisely when it has the least to do, which is
	# when an empty section is most likely to read as a failure.
	local apt_output="$machine/apt-output"
	local apt_result
	apt_result="$(
		apt_upgradable_count() { printf '0\n'; }
		sudo() { :; }
		_update_apt_packages >"$apt_output" 2>&1
		printf '%s' "$UPGRADE_STEP_ACTIVE_RESULT"
	)" || return 1
	[[ -s "$apt_output" ]] || return 1
	[[ "$apt_result" == checked-no-change ]]
)

test_copilot_update_management_is_absent() {
	! declare -F copilot_command >/dev/null || return 1
	! declare -F copilot_installed_version >/dev/null || return 1
	! declare -F copilot_is_installed >/dev/null || return 1
	! declare -F check_copilot_cli >/dev/null || return 1
	! declare -F upgrade_copilot_cli >/dev/null
}

test_apt_report_probe_uses_cached_indices_without_sudo() (
	local count sudo_calls=0
	apt-get() { printf '%s\n' 'Inst cached-package'; }
	sudo() {
		sudo_calls=$((sudo_calls + 1))
		return 99
	}
	count="$(apt_upgradable_count)"
	[[ "$count" -eq 1 ]] || return 1
	[[ "$sudo_calls" -eq 0 ]]
)

test_apt_report_does_not_claim_cached_indices_are_current() (
	local output
	apt_upgradable_count() { printf '0\n'; }
	output="$(check_apt || true)"
	[[ "$output" == 'apt packages|system packages|none (cached)|refresh-required' ]]
)

test_installed_version_reports_installed_when_version_command_fails() (
	local bin_dir="$TEST_HARNESS_ROOT/broken-version-bin"
	mkdir -p "$bin_dir"
	# A tool that exists but whose --version fails must report "installed",
	# not an empty cell. `cmd --version | head -n1 || echo installed` could
	# never do this: head exits 0 on empty input.
	printf '#!/bin/sh\nexit 3\n' >"$bin_dir/claude"
	chmod +x "$bin_dir/claude"
	[[ "$(PATH="$bin_dir:/usr/bin:/bin" HOME="$TEST_HARNESS_ROOT" claude_installed_version)" == 'installed' ]] || return 1

	printf '#!/bin/sh\nexit 3\n' >"$bin_dir/lazydocker"
	chmod +x "$bin_dir/lazydocker"
	[[ "$(PATH="$bin_dir:/usr/bin:/bin" HOME="$TEST_HARNESS_ROOT" lazydocker_installed_version)" == "$NOT_INSTALLED" ]]
)

test_status_and_update_share_one_tool_resolver() (
	# Both paths must find the same executable, including the ~/.local/bin
	# fallback, so status and update cannot disagree about what is installed.
	local home_dir="$TEST_HARNESS_ROOT/shared-resolver-home"
	mkdir -p "$home_dir/.local/bin"
	printf '#!/bin/sh\necho 9.9.9\n' >"$home_dir/.local/bin/claude"
	chmod +x "$home_dir/.local/bin/claude"
	local empty="$TEST_HARNESS_ROOT/shared-resolver-bin"
	mkdir -p "$empty"
	[[ "$(PATH="$empty:/usr/bin:/bin" HOME="$home_dir" tool_resolve claude)" == "$home_dir/.local/bin/claude" ]] || return 1
	[[ "$(PATH="$empty:/usr/bin:/bin" HOME="$home_dir" claude_installed_version)" == '9.9.9' ]]
)

test_update_skips_unselected_runtime_or_fonts() (
	local key="$1" selection="$2" calls="$TEST_HARNESS_ROOT/selection-calls" result=''
	: >"$calls"
	_load_nvm() { :; }
	node() { printf 'v24.1.0\n'; }
	nvm() { printf '%s\n' "$selection"; }
	npm() { printf '11.1.0\n'; }
	asdf() {
		[[ "$1" == current ]] || return 0
		case "$selection" in
		absent) return 1 ;;
		uninstalled) printf 'golang 1.25.0 %s false - Run asdf install golang 1.25.0\n' "$HOME/.tool-versions" ;;
		override) printf 'golang 1.25.0 ASDF_GOLANG_VERSION true\n' ;;
		*) printf 'golang %s %s true\n' "$selection" "$HOME/.tool-versions" ;;
		esac
	}
	_run_quiet_command() { printf '%s\n' "$*" >>"$calls"; }
	install_ubuntu_sans_mono_fonts() { printf 'installed\n' >>"$calls"; }
	upgrade_result_set() { result="$1"; }
	if [[ "$selection" == unversioned ]]; then
		mkdir -p "$HOME/.local/share/fonts/ubuntu-sans-mono"
		touch "$HOME/.local/share/fonts/ubuntu-sans-mono/Local.ttf"
	fi
	ubuntu_sans_mono_latest_version() { printf '1.1.1\n'; }
	"upgrade_$key" 12.1.0 >/dev/null || return 1
	[[ ! -s "$calls" && "$result" == skipped ]]
)

test_update_version_comparison() (
	local key="$1" observed=1.2.3 remote expected rc row
	node_installed_version() { printf '%s\n' "$observed"; }
	npm_installed_version() { printf '%s\n' "$observed"; }
	go_installed_version() { printf '%s\n' "$observed"; }
	ubuntu_sans_mono_installed_version() { printf '%s\n' "$observed"; }
	node_lts_version() { printf '%s\n' "$remote"; }
	npm_available_version() { printf '%s\n' "$remote"; }
	go_latest_version() { printf '%s\n' "$remote"; }
	ubuntu_sans_mono_latest_version() { printf '%s\n' "$remote"; }
	for remote in '—' '' 'N/A' '1.2.3' '1.2.2' '1.2.4'; do
		case "$remote" in
		1.2.2 | 1.2.3) expected=current ;;
		1.2.4) expected=upgrade ;;
		*) expected=unknown ;;
		esac
		rc=0
		row="$("check_$key")" || rc=$?
		[[ "${row##*|}" == "$expected" ]] || return 1
		[[ ("$rc" == 0 && "$expected" == upgrade) || ("$rc" != 0 && "$expected" != upgrade) ]] || return 1
	done
)
for key in go node npm; do
	expect_success "$key update preserves system selection" test_update_skips_unselected_runtime_or_fonts "$key" system
done
for state in absent uninstalled override; do
	expect_success "Go update skips $state selection" test_update_skips_unselected_runtime_or_fonts go "$state"
done
for state in absent unversioned; do
	expect_success "Font update preserves $state installation" test_update_skips_unselected_runtime_or_fonts ubuntu_sans_mono "$state"
done
for key in go node npm ubuntu_sans_mono; do
	expect_success "$key reports comparable and unknown release versions" test_update_version_comparison "$key"
done

test_current_font_update_reports_one_skip() (
	local output result=''
	ubuntu_sans_mono_installed_version() { printf '1.100\n'; }
	ubuntu_sans_mono_latest_version() { printf '1.100\n'; }
	install_ubuntu_sans_mono_windows() { [[ "${2:-}" == --quiet-current ]] || printf 'SKIP windows\n'; }
	log_skip() { printf 'SKIP %s\n' "$*"; }
	upgrade_result_set() { :; }
	output="$(upgrade_ubuntu_sans_mono)" || return 1
	[[ "$output" == "SKIP Ubuntu Sans Mono fonts already up to date (1.100)" ]]
)
expect_success 'current font update reports a single skip' test_current_font_update_reports_one_skip

expect_success 'installed-version reports installed when the version command fails' test_installed_version_reports_installed_when_version_command_fails
expect_success 'status and update share one tool resolver' test_status_and_update_share_one_tool_resolver
expect_success 'downstream execution runs apt refresh first, then every managed step' test_downstream_executes_apt_first_then_every_managed_step
expect_success 'a failed step reports partial rather than plain failure' test_a_failed_step_reports_partial_rather_than_plain_failure
expect_success 'an apt refresh failure reports partial too' test_an_apt_refresh_failure_reports_partial_too
expect_success 'update rejects the retired --all flag' test_update_rejects_the_retired_all_flag
expect_success 'Node.js probe follows nvm default instead of a stale shell PATH' test_node_probe_uses_nvm_default_when_shell_path_is_stale
expect_success 'npm probe reports upgrade current and missing states' test_npm_probe_reports_upgrade_current_and_missing_states
expect_success 'npm version verification accepts only safe equal or newer versions' test_npm_version_reached_requires_a_safe_equal_or_newer_version
expect_success 'npm upgrade scenario matrix preserves fallback and verification contracts' test_npm_upgrade_scenario_matrix
expect_success 'npm upgrade skips NVM and npm install when already current' test_npm_upgrade_skips_commands_when_already_current
expect_success 'npm failed post-check records a copyable failed step' test_npm_failed_postcheck_sets_retryable_failed_step
expect_success 'unverifiable CLI probes label latest freshness unchecked' test_unverifiable_cli_probes_label_latest_unchecked
expect_success 'Codex update probe reports standalone, absent, and external states' test_codex_probe_reports_ownership_and_release_states
expect_success 'Codex update application records changed, unchanged, skipped, and failed outcomes' test_codex_update_application_preserves_ownership_and_result_truth
expect_success 'current or newer Codex never runs a failing installer' test_codex_current_release_skips_a_failing_installer
expect_success 'verified Codex upgrade must reach the available version' test_codex_verified_upgrade_checks_the_resulting_version
expect_success 'Codex update retry uses the guarded Dotfiles workflow' test_codex_retry_registry_uses_dotfiles_update
expect_success 'Graphify update probe distinguishes uv-owned and external installs' test_graphify_probe_reports_uv_owned_and_external_states
expect_success 'Graphify update probe skips an absent CLI' test_graphify_probe_skips_when_not_installed
expect_success 'Boost probe reports managed external and absent states' test_boost_probe_reports_managed_external_and_absent_states
expect_success 'Boost update reconciles only a Dotfiles-owned binary' test_boost_update_reconciles_only_dotfiles_owned_binary
expect_success 'Graphify update uses uv tool upgrade' test_graphify_upgrade_uses_uv_tool_upgrade
expect_success 'Graphify update with nothing new is already current' test_graphify_upgrade_with_nothing_new_is_already_current
expect_success 'Graphify update retries with system certificates after failure' test_graphify_upgrade_retries_with_system_certs_after_failure
expect_success 'Graphify first-attempt error is quiet when the retry works' test_graphify_first_attempt_error_is_quiet_when_the_retry_works
expect_success 'Graphify update failures include a copyable retry command' test_graphify_upgrade_failure_has_copyable_retry_command
expect_success 'upgrade step marks failures in red with retry command' test_upgrade_step_marks_failures_in_red_with_retry_command
expect_success 'upgrade step respects NO_COLOR and retains retry command' test_upgrade_step_respects_no_color_with_retry_command
expect_success 'upgrade step omits failure marker after success' test_upgrade_step_omits_failure_marker_after_success
expect_success 'Node.js upgrade stops when nvm install fails' test_node_upgrade_stops_when_nvm_install_fails
expect_success 'Node.js upgrade reports the observed version change' test_node_upgrade_reports_observed_version_changes
expect_success 'Go upgrade stops when asdf install fails' test_go_upgrade_stops_when_asdf_install_fails
expect_success 'Go reads asdf from where the installer put it' test_go_reads_asdf_from_where_the_installer_put_it
expect_success 'Cursor update falls back to the official installer after agent update failure' test_cursor_update_falls_back_to_official_installer
expect_success 'a machine that moved to Grok Build is left alone' test_a_switch_to_grok_build_is_left_alone
expect_success 'a self-update is reported by its versions' test_a_self_update_is_reported_by_its_versions
expect_success 'a Windows cursor is never executed' test_a_windows_cursor_is_never_executed
expect_success 'the apt upgrade is quiet and reported as updated' test_the_apt_upgrade_is_quiet_and_reported_as_updated
expect_success 'a failed apt upgrade still shows its output' test_a_failed_apt_upgrade_still_shows_its_output
expect_success 'every upgrade step says something' test_every_upgrade_step_says_something
expect_success 'Copilot has no update helpers' test_copilot_update_management_is_absent
expect_success 'pre-confirmation apt report probing never invokes sudo' test_apt_report_probe_uses_cached_indices_without_sudo

expect_success 'apt preview labels cached metadata without claiming it is current' test_apt_report_does_not_claim_cached_indices_are_current

finish_tests
