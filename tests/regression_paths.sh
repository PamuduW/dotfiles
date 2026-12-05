#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
source "$ROOT/tests/lib/harness.sh"
test_harness_report_init

test_docker_stops_before_restart_on_config_failure() {
	local tmp="$1"
	RESTART_MARKER="$tmp/restarted" bash -c '
		source "$1/scripts/lib/installers/logging.sh"
		source "$1/scripts/lib/installers/docker.sh"
		docker() { printf "Docker version test\n"; }
		groups() { printf "docker\n"; }
		configure_docker_daemon() { return 1; }
		restart_docker_service() { : >"$RESTART_MARKER"; }
		install_docker
	' _ "$ROOT" "$tmp"
}

test_docker_restarts_only_when_its_config_changed() {
	# Break caught: every full update restarted Docker, stopping running
	# containers, although the daemon config had not changed.
	local tmp="$1"
	RESTART_MARKER="$tmp/unchanged" bash -c '
		source "$1/scripts/lib/installers/logging.sh"
		source "$1/scripts/lib/installers/docker.sh"
		docker() { printf "Docker version test\n"; }
		groups() { printf "docker\n"; }
		configure_docker_daemon() { DOCKER_DAEMON_CHANGED=0; }
		restart_docker_service() { : >"$RESTART_MARKER"; }
		install_docker >/dev/null
	' _ "$ROOT" "$tmp" || return 1
	[[ ! -e "$tmp/unchanged" ]] || return 1
	RESTART_MARKER="$tmp/changed" bash -c '
		source "$1/scripts/lib/installers/logging.sh"
		source "$1/scripts/lib/installers/docker.sh"
		docker() { printf "Docker version test\n"; }
		groups() { printf "docker\n"; }
		configure_docker_daemon() { DOCKER_DAEMON_CHANGED=1; }
		restart_docker_service() { : >"$RESTART_MARKER"; }
		install_docker >/dev/null
	' _ "$ROOT" "$tmp" || return 1
	[[ -e "$tmp/changed" ]]
}

test_docker_merge_temp_file_uses_sudo_boundary() {
	# Both temporaries: the merge destination, and the empty-object source the
	# fresh-install path merges onto. A user-owned 0600 mktemp file can reject
	# the root-run Python writer on constrained WSL mounts.
	local installer="$ROOT/scripts/lib/installers/docker.sh"
	grep -Fq 'tmp_file="$(sudo mktemp)"' "$installer" &&
		grep -Fq 'source_file="$(sudo mktemp)"' "$installer" &&
		grep -Fq 'sudo tee "$source_file" >/dev/null' "$installer" &&
		grep -Fq 'sudo rm -f "$tmp_file"' "$installer" &&
		grep -Fq 'sudo rm -f "$source_file"' "$installer"
}

test_removed_commands_are_unknown() {
	local cmd output rc
	for cmd in summary upgrade self; do
		set +e
		output="$($ROOT/bin/bin/dotfiles "$cmd" 2>&1)"
		rc=$?
		set -e
		[[ "$rc" -ne 0 && "$output" == *'Unknown command'* ]] || return 1
	done
}

test_report_separator_has_no_stray_trailing_dash() {
	local output
	output="$(NO_COLOR=1 bash -c 'source "$1/tui/report_table.sh"; rt_print_table_columns' _ "$DOTFILES_SHARED_LIB")"
	[[ "$(printf '%s\n' "$output" | wc -l | tr -d ' ')" -eq 2 ]] &&
		[[ "$(printf '%s\n' "$output" | sed -n '2p')" == *+*+* ]] &&
		! printf '%s\n' "$output" | sed -n '2p' | grep -Eq -- '-[0-9]+$'
}

test_help_omits_removed_commands() {
	local output
	output="$($ROOT/bin/bin/dotfiles help 2>&1)"
	! printf '%s\n' "$output" | grep -Eq '^  (summary|upgrade|self)([[:space:]]|$)'
}

test_github_api_failure_names_source_without_leaking_token() {
	local output
	output="$(PATH="$1:/usr/bin:/bin" GITHUB_TOKEN=top-secret bash -c '
		source "$2/scripts/lib/github_api.sh"
		github_api_release_json asdf-vm/asdf
	' _ "$1" "$ROOT" 2>&1)" || true
	[[ "$output" == *'GitHub Releases API request failed for asdf-vm/asdf'* ]] &&
		[[ "$output" != *'top-secret'* ]]
}

test_failed_submenu_action_returns_to_menu_after_pause() {
	local output
	output="$(bash -c '
		set -euo pipefail
		source "$1/tui/menu_runner.sh"
		state_file="$2/menu-loop-count"
		printf "0\\n" >"$state_file"
		menu_simple_run() {
			calls="$(<"$state_file")"
			calls=$((calls + 1))
			printf "%s\\n" "$calls" >"$state_file"
			if ((calls == 1)); then
				printf "bootstrap\\n"
			else
				return 1
			fi
		}
		ui_clear() { :; }
		ui_pause() { printf "PAUSE_REACHED\\n"; }
		dispatch() { return 1; }
		labels=("Bootstrap" "Back")
		keys=(bootstrap back)
		menu_submenu_loop "Test" "Test" labels keys dispatch
		printf "LOOP_RETURNED\\n"
	' _ "$DOTFILES_SHARED_LIB" "$1" 2>&1)"
	[[ "$output" == *"PAUSE_REACHED"* ]] && [[ "$output" == *"LOOP_RETURNED"* ]]
}

test_failed_github_release_install_cleans_up_without_unbound_variable() {
	local output
	output="$(TEST_TMPDIR="$1" bash -c '
		set -euo pipefail
		source "$2/scripts/lib/installers/github_release.sh"
		lazy_cli_command() { return 1; }
		github_latest_release_version() { printf "1.2.3\\n"; }
		_linux_github_arch_suffix() { printf "x86_64\\n"; }
		log_step() { :; }
		mktemp() { command mktemp -d "$TEST_TMPDIR/release.XXXXXX"; }
		curl() { :; }
		sha256sum() { return 1; }
		run_install() { install_lazygit_from_github || :; }
		run_install
		[[ -z "$(find "$TEST_TMPDIR" -mindepth 1 -maxdepth 1 -type d -print -quit)" ]]
	' _ "$1" "$ROOT" 2>&1)"
	[[ "$output" != *"unbound variable"* ]]
}

test_cli_probes_find_installed_local_binaries_before_path_refresh() {
	local home_dir="$1/probe-home" output
	mkdir -p "$home_dir/.local/bin"
	touch "$home_dir/.local/bin/agent" "$home_dir/.local/bin/claude"
	chmod +x "$home_dir/.local/bin/agent" "$home_dir/.local/bin/claude"
	output="$(HOME="$home_dir" PATH="/usr/bin:/bin" bash -c '
		source "$1/scripts/lib/components/probes.sh"
		_comp_probe_cursor_cli
		_comp_probe_claude_cli
	' _ "$ROOT")"
	[[ "$output" == $'installed|cursor cli\ninstalled|claude cli' ]]
}

test_graphify_component_probe_is_defined() {
	bash -c '
		set -euo pipefail
		source "$1/scripts/lib/components/probes.sh"
		declare -F _comp_probe_graphify_cli >/dev/null
	' _ "$ROOT"
}

test_lazygit_uses_current_lowercase_linux_release_asset() {
	local url_log="$1/lazygit-urls"
	local home_dir="$1/lazygit-download-home"
	mkdir -p "$home_dir"
	HOME="$home_dir" XDG_CONFIG_HOME="$home_dir/.config" URL_LOG="$url_log" bash -c '
		set -euo pipefail
		source "$1/scripts/lib/installers/github_release.sh"
		lazy_cli_command() { return 1; }
		github_latest_release_version() { printf "1.2.3\\n"; }
		_linux_github_arch_suffix() { printf "x86_64\\n"; }
		log_step() { :; }
		curl() {
			local output="" arg
			while (($#)); do
				arg="$1"
				shift
				[[ "$arg" == "-o" ]] && { output="$1"; shift; }
			done
			printf "%s\\n" "$arg" >>"$URL_LOG"
			: >"$output"
		}
		sha256sum() { return 1; }
		install_lazygit_from_github >/dev/null 2>&1 || :
	' _ "$ROOT"
	grep -Fqx 'https://github.com/jesseduffield/lazygit/releases/download/v1.2.3/lazygit_1.2.3_linux_x86_64.tar.gz' "$url_log"
}

test_github_token_config_is_private_and_scoped() {
	local home_dir="$1/token-home" output
	output="$(HOME="$home_dir" XDG_CONFIG_HOME="$home_dir/config" bash -c '
		set -euo pipefail
		source "$1/scripts/lib/github_token.sh"
		github_token_write "test_token_fixture_abcdefghijklmnopqrstuvwxyz1234567890"
		[[ "$(stat -c %a "$(github_token_file)")" == "600" ]]
		unset GITHUB_TOKEN
		github_token_export_if_valid
		[[ "$GITHUB_TOKEN" == "test_token_fixture_abcdefghijklmnopqrstuvwxyz1234567890" ]]
	' _ "$ROOT" 2>&1)" || return 1
	[[ "$output" != *"test_token_fixture_abcdefghijklmnopqrstuvwxyz1234567890"* ]]
}

main() {
	local tmp
	tmp="$(mktemp -d)"
	trap 'rm -rf -- "${tmp:-}"' EXIT

	expect_failure 'Docker config failure prevents restart' test_docker_stops_before_restart_on_config_failure "$tmp"
	expect_success 'Docker merge temporary file stays in the sudo boundary' test_docker_merge_temp_file_uses_sudo_boundary
	expect_success 'Docker restarts only when its config changed' test_docker_restarts_only_when_its_config_changed "$tmp"
	if [[ ! -e "$tmp/restarted" ]]; then
		pass 'Docker restart was not attempted'
	else
		fail 'Docker restart was not attempted'
	fi
	expect_success 'removed dotfiles commands are unknown' test_removed_commands_are_unknown
	expect_success 'removed dotfiles commands are absent from help' test_help_omits_removed_commands
	expect_success 'report separator has no stray trailing dash' test_report_separator_has_no_stray_trailing_dash

	local curl_dir="$tmp/curl-bin"
	mkdir -p "$curl_dir"
	printf '%s\n' '#!/usr/bin/env bash' 'echo "curl: (22) The requested URL returned error: 403" >&2' 'exit 22' >"$curl_dir/curl"
	chmod +x "$curl_dir/curl"
	expect_success 'GitHub API failures are diagnosable without token leakage' test_github_api_failure_names_source_without_leaking_token "$curl_dir"
	expect_success 'failed submenu action pauses and returns to the menu' test_failed_submenu_action_returns_to_menu_after_pause "$tmp"
	expect_success 'failed GitHub release install cleans up without an unbound variable' test_failed_github_release_install_cleans_up_without_unbound_variable "$tmp"
	expect_success 'CLI probes find installed local binaries before PATH refresh' test_cli_probes_find_installed_local_binaries_before_path_refresh "$tmp"
	expect_success 'Graphify component probe is defined' test_graphify_component_probe_is_defined
	mkdir -p "$tmp/caller-home/.local/bin"
	touch "$tmp/caller-home/.local/bin/lazygit"
	chmod +x "$tmp/caller-home/.local/bin/lazygit"
	HOME="$tmp/caller-home" expect_success 'lazygit uses the current lowercase Linux release asset with an existing caller installation' test_lazygit_uses_current_lowercase_linux_release_asset "$tmp"
	expect_success 'GitHub token config is private and scoped' test_github_token_config_is_private_and_scoped "$tmp"

	finish_tests
}

main "$@"
