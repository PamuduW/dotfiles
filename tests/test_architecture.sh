#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2317  # Loader paths and indirect test doubles.
# Architecture fitness rules.
#
# These are structural assertions, not behavior: they grep the source to keep
# one implementation of a thing where there should be one. They are grouped
# here on purpose, because a refactor that moves code will trip them and the
# right response is usually to update the rule, not to delete it.
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$TEST_DIR/.." && pwd)"
source "$TEST_DIR/lib/harness.sh"
test_harness_init
test_harness_report_init
source "$TEST_DIR/lib/dotfiles_env.sh"

test_interactivity_depends_on_the_terminal_not_stdin() (
	# Break caught: `-t 0` is false whenever the installer is a child of
	# something reading a pipe -- `curl ... | bash` running bootstrap.sh above
	# all -- so the component menu was skipped for exactly the operator sitting
	# there waiting to use it. The menu reads the terminal through the shared
	# adapter, so the terminal is what the decision must depend on.
	local hits
	hits="$(rg -n 'DOTFILES_INTERACTIVE_TTY=true' -A0 -B3 \
		"$REPO_DIR/scripts" --glob '!tests/**' | rg -- '-t 0' || true)"
	[[ -z "$hits" ]] || {
		printf 'interactivity decided by stdin rather than the terminal:\n%s\n' "$hits" >&2
		return 1
	}
	# And the adapter is what answers it.
	rg -q 'if tty_available; then' "$REPO_DIR/scripts/install.sh" &&
		rg -q 'if tty_available; then' "$REPO_DIR/scripts/lib/bootstrap.sh"
)

test_a_prompt_never_reads_stdin() (
	# Break caught: the update confirmation read stdin, which under a piped
	# bootstrap is the pipe. It hit EOF, answered its own question, and skipped
	# every downstream upgrade -- prompt and "skipped" printed on one line with
	# nobody having typed anything. The previous guard only looked for `-t 0`,
	# so a bare read walked past it.
	#
	# Loop reads consume a stream on purpose; a standalone read must say where
	# its input comes from, which for a prompt is the shared TTY adapter.
	#
	# `-u <fd>` says it as plainly as `<` does, and is the only way to read from
	# a descriptor the caller already owns -- which is what a keystroke-pending
	# check on an open terminal needs. A bare `read -r` still fails here.
	local hits
	hits="$(rg -n '(^|[;&|]|\s)read\s+-' "$REPO_DIR/scripts" "$REPO_DIR/bin" \
		--glob '!tests/**' | rg -v 'while |until ' | rg -v '<' | rg -v '\s-u\s' || true)"
	[[ -z "$hits" ]] || {
		printf 'prompt reads stdin instead of the terminal:\n%s\n' "$hits" >&2
		return 1
	}
	rg -q 'read_tty_line answer' "$REPO_DIR/scripts/lib/update_workflow.sh"
)

test_sibling_repository_is_named_agentbot() (
	# The sibling repository and its checkout directory are `agentbot`, matching
	# the CLI. The only surviving references to the old name are the legacy
	# GitHub-token config directory and the tests that pin it: that is a real
	# historical path on disk from the earlier product rename, not a repository
	# name, and renaming it would strand an existing token file. Those lines all
	# name a config directory, so they are recognised by that rather than by
	# being listed file by file.
	local old_name hits
	old_name='agent'"_bootstrap"
	# Two deliberate exceptions: the legacy token config directory, and the
	# bootstrap line that adopts a checkout made before the rename.
	hits="$(rg -n --glob '!log/**' --glob '!tests/test_architecture.sh' \
		"$old_name" "$REPO_DIR" |
		rg -v 'github\.env|XDG_CONFIG_HOME' |
		rg -v "^[^:]*bootstrap\.sh:[0-9]+:\s*local legacy=" || true)"
	[[ -z "$hits" ]] || {
		printf 'unexpected old repository name:\n%s\n' "$hits" >&2
		return 1
	}
)

test_repository_update_has_no_reload_hook() (
	! declare -F repo_update_wait_for_reload >/dev/null 2>&1
	! declare -F repo_update_relaunch >/dev/null 2>&1
)

test_terminal_device_access_is_centralized() (
	! rg -n '/dev/tty' "$REPO_DIR/scripts" "$REPO_DIR/bin/bin/dotfiles" \
		--glob '!**/shared/tui/tty.sh' --glob '!tests/**'
)

test_dotfiles_cli_is_a_thin_adapter_over_update_modules() (
	[[ -f "$REPO_DIR/scripts/lib/update_components.sh" ]]
	[[ -f "$REPO_DIR/scripts/lib/update_workflow.sh" ]]
	(("$(wc -l <"$REPO_DIR/bin/bin/dotfiles")" < 400))
	! rg -n '^(install_lazygit_from_github|install_lazydocker_from_github|install_ubuntu_sans_mono_fonts|_repo_update_change_count|_repo_update_history_detail)\(\)' \
		"$REPO_DIR/bin/bin/dotfiles"
)

test_full_update_loader_provides_codex_sync_dependency() (
	bash -c '
		set -euo pipefail
		DOTFILES_SOURCE_ONLY=1 source "$1/bin/bin/dotfiles"
		dotfiles_load_command full-update
		declare -F codex_sync_standalone >/dev/null
	' _ "$REPO_DIR"
)

test_read_only_cli_commands_do_not_load_mutating_modules() (
	local command trace
	for command in help status; do
		trace="$TEST_HARNESS_ROOT/${command}.source-trace"
		NO_COLOR=1 COMP_PROBE_TIMEOUT_SECONDS=0.2 \
			bash -x "$REPO_DIR/bin/bin/dotfiles" "$command" >/dev/null 2>"$trace" || {
				[[ "$command" == status ]] || return 1
			}
		! rg -n '^\+ source .*/scripts/lib/(update[^/]*|updates/|full_update|installers/)' "$trace" || return 1
	done
)

test_four_column_table_layout_has_one_shared_implementation() (
	rg -q '^rt_print_four_column_header\(\)' "$DOTFILES_SHARED_LIB/tui/report_table.sh"
	rg -q '^rt_print_four_column_row\(\)' "$DOTFILES_SHARED_LIB/tui/report_table.sh"
	! rg -n '^(_update|_repo_update)_(fit_text|table_rule|print_plain_cell|print_colored_cell)\(\)' \
		"$REPO_DIR/scripts/lib/update_workflow.sh" "$REPO_DIR/scripts/lib/repo_update.sh"
)

test_single_repository_install_and_update_use_one_runner() (
	declare -F repo_update_run >/dev/null
	[[ "$(declare -f _dotfiles_install_repo_gate)" == *repo_update_run* ]]
	[[ "$(declare -f _dotfiles_run_update)" == *repo_update_run* ]]
	[[ "$(declare -f cmd_update)" == *_dotfiles_run_update* ]]
)

test_repository_has_one_validation_entrypoint_and_ci() (
	local install_step tool
	[[ -x "$REPO_DIR/tests/run.sh" && -x "$REPO_DIR/scripts/validate.sh" ]]
	rg -q 'test_\*\.sh' "$REPO_DIR/tests/run.sh"
	rg -q 'scripts/validate.sh' "$REPO_DIR/.github/workflows/validate.yml"
	# Every apt-get install line in the workflow, not the only one: a second
	# job with its own install step used to break this by leaving the first
	# line's last tool followed by a newline rather than a space.
	install_step="$(grep 'apt-get install' "$REPO_DIR/.github/workflows/validate.yml")"
	rg -q 'fetch-shfmt.sh' "$REPO_DIR/.github/workflows/validate.yml"
	for tool in shellcheck ripgrep; do
		grep -qw -- "$tool" <<<"$install_step" || return 1
	done
)

test_installer_help_exits_before_log_initialization() (
	local help_line log_line probe_dir
	help_line="$(rg -n '^if \[\[.*(--help|-h)' "$REPO_DIR/scripts/install.sh" | head -n1 | cut -d: -f1)"
	log_line="$(rg -n 'source .*scripts/lib/action_log\.sh' "$REPO_DIR/scripts/install.sh" | head -n1 | cut -d: -f1)"
	[[ -n "$help_line" && -n "$log_line" && "$help_line" -lt "$log_line" ]] || return 1

	# Loading the library must not create anything; only start_action_log may.
	probe_dir="$TEST_HARNESS_ROOT/action-log-probe"
	mkdir -p "$probe_dir"
	(
		DOTFILES_DIR="$probe_dir"
		# shellcheck source=scripts/lib/action_log.sh
		source "$REPO_DIR/scripts/lib/action_log.sh"
	)
	[[ ! -e "$probe_dir/log" ]]
)

test_package_installs_wait_for_the_dpkg_lock() (
	# Break caught: a fresh Ubuntu 26.04 boots into unattended-upgrades, which
	# holds the dpkg frontend lock for minutes. `dpkg -i` and a bare
	# `apt-get install` both fail on it at once, and the PowerShell step died
	# mid-install. Every package mutation waits for the lock instead.
	local hits
	hits="$({
		rg -n 'sudo dpkg -i' "$REPO_DIR/scripts" "$REPO_DIR/bootstrap.sh"
		rg -n 'sudo apt-get .*(install|upgrade)' "$REPO_DIR/scripts" "$REPO_DIR/bootstrap.sh" |
			rg -v 'DPkg::Lock::Timeout=|\]='"'"
	} || true)"
	[[ -z "$hits" ]] || {
		printf 'package mutation that does not wait for the dpkg lock:\n%s\n' "$hits" >&2
		return 1
	}
)

check 'repository update has no reload hook' test_repository_update_has_no_reload_hook
check 'sibling repository is named agentbot' test_sibling_repository_is_named_agentbot
check 'interactivity depends on the terminal, not stdin' test_interactivity_depends_on_the_terminal_not_stdin
check 'a prompt never reads stdin' test_a_prompt_never_reads_stdin
check 'all terminal device access goes through the shared TTY adapter' test_terminal_device_access_is_centralized
check 'dotfiles CLI is a thin adapter over shared update modules' test_dotfiles_cli_is_a_thin_adapter_over_update_modules
check 'full-update loader provides the Codex standalone sync dependency' test_full_update_loader_provides_codex_sync_dependency
check 'read-only CLI commands do not load mutating modules' test_read_only_cli_commands_do_not_load_mutating_modules
check 'four-column reports share one ANSI-safe table layout implementation' test_four_column_table_layout_has_one_shared_implementation
check 'Dotfiles install and update use the same repository runner' test_single_repository_install_and_update_use_one_runner
check 'repository has one local validation entrypoint wired into CI' test_repository_has_one_validation_entrypoint_and_ci
check 'installer help exits before log initialization' test_installer_help_exits_before_log_initialization
check 'package installs wait for the dpkg lock' test_package_installs_wait_for_the_dpkg_lock

test_harness_cleanup
finish_tests
