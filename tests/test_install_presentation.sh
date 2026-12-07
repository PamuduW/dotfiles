#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$TEST_DIR/.." && pwd)"
source "$TEST_DIR/lib/harness.sh"
test_harness_init

# shellcheck source=/dev/null
source "$DOTFILES_SHARED_LIB/tui/menu_render.sh"
# shellcheck source=/dev/null
source "$DOTFILES_SHARED_LIB/tui/tty.sh"
# shellcheck source=/dev/null
source "$DOTFILES_SHARED_LIB/tui/report_table.sh"
# shellcheck source=/dev/null
source "$DOTFILES_SHARED_LIB/tui/ui.sh"
source "$REPO_DIR/scripts/lib/installers/logging.sh"
# shellcheck source=scripts/lib/components/probes.sh
source "$REPO_DIR/scripts/lib/components/probes.sh"
# shellcheck source=scripts/lib/components/install_dispatch.sh
source "$REPO_DIR/scripts/lib/components/install_dispatch.sh"
ui_init_colors

test_harness_report_init

test_the_closing_line_says_how_it_went_in_colour() (
	# The update has always closed in green or red; the install said the same
	# thing in plain text.
	unset NO_COLOR
	FORCE_COLOR=1
	ui_init_colors
	local good bad
	good="$(printf '  %sInstall finished — %d component(s) look good.%s' "$C_GREEN" 20 "$C_RESET")"
	bad="$(printf '  %sInstall finished — %d ok, %d need attention.%s' "$C_YELLOW" 19 1 "$C_RESET")"
	# Yellow, not the update's red: "need attention" is yellow in the result
	# vocabulary everywhere else, and a partial install is not a failed one --
	# it has its own exit status for exactly that reason.
	grep -Fq "$good" <<<"$(_install_closing_lines 20 0)" || return 1
	grep -Fq "$bad" <<<"$(_install_closing_lines 19 1)"
)

test_the_shell_notice_waits_for_a_reason() (
	# The notice is about the operator's current shell being stale. Only the
	# stow component changes what a login shell loads, so a run that installed
	# docker was telling them to restart for nothing.
	unset DOTFILES_SHELL_SNAPSHOT
	declare -A INSTALL_COMPONENT_RESULT=([docker]=completed)
	[[ -z "$(_install_shell_notice)" ]] || return 1
	INSTALL_COMPONENT_RESULT[dotfiles]=completed
	grep -Fq 'exec bash -l' <<<"$(_install_shell_notice)"
)

test_the_shell_notice_needs_changed_shell_files() (
	# Stow completes on every run, so completing is not a reason by itself.
	export HOME="$TEST_HARNESS_ROOT/shell-notice-home"
	mkdir -p "$HOME"
	printf 'one\n' >"$HOME/.bashrc"
	declare -A INSTALL_COMPONENT_RESULT=([dotfiles]=completed)
	DOTFILES_SHELL_SNAPSHOT="$(dotfiles_shell_config_snapshot)"
	[[ -z "$(_install_shell_notice)" ]] || return 1
	# A repository fast-forward changes .bashrc through the link, not stow.
	printf 'two\n' >"$HOME/.bashrc"
	grep -Fq 'exec bash -l' <<<"$(_install_shell_notice)"
)

test_install_legend_uses_status_colors() {
	local output
	unset NO_COLOR
	FORCE_COLOR=1
	ui_init_colors
	output="$(_log_legend_line)"
	[[ "$output" == *"${C_CYAN}STEP=starting${C_RESET}"* ]] || return 1
	[[ "$output" == *"${C_GREEN}OK=completed${C_RESET}"* ]] || return 1
	[[ "$output" == *"${C_DIM}SKIP=already satisfied${C_RESET}"* ]] || return 1
	[[ "$output" == *"${C_YELLOW}WARN=needs attention${C_RESET}"* ]]
}

test_install_status_markers_use_semantic_colors() {
	local output
	unset NO_COLOR
	FORCE_COLOR=1
	ui_init_colors
	# Two spaces, the same left edge the headers and tables use.
	output="$(log_step 'starting')"
	[[ "$output" == "  ${C_CYAN}[STEP]${C_RESET} starting" ]] || return 1
	output="$(log_ok 'completed')"
	[[ "$output" == "  ${C_GREEN}[OK]${C_RESET} completed" ]] || return 1
	output="$(log_skip 'already satisfied')"
	[[ "$output" == "  ${C_DIM}[SKIP]${C_RESET} already satisfied" ]] || return 1
	output="$(log_warn 'needs attention')"
	[[ "$output" == "  ${C_YELLOW}[WARN]${C_RESET} needs attention" ]]
}

test_confirm_hint_uses_colored_action_keys() {
	local output
	output="$(ui_color_input_hint '  [c]onfirm  [e]dit  [q] back to menu')"
	[[ "$output" == *"${C_CYAN}[c]${C_RESET}"* ]] || return 1
	[[ "$output" == *"${C_CYAN}[e]${C_RESET}"* ]] || return 1
	[[ "$output" == *"${C_CYAN}[q]${C_RESET}"* ]]
}

test_install_confirm_prompt_colors_full_action_text() {
	local output
	unset NO_COLOR
	FORCE_COLOR=1
	ui_init_colors
	output="$(ui_install_confirm_prompt)"
	[[ "$output" == "  ${C_CYAN}c${C_RESET} confirm   ${C_CYAN}x${C_RESET} confirm_forced   ${C_CYAN}e${C_RESET} edit   ${C_CYAN}q${C_RESET} back_to_menu : ${C_RESET}" ]]
}

test_shortcut_hint_keeps_labels_undimmed() {
	local output
	NO_COLOR='' FORCE_COLOR=1 ui_init_colors
	output="$(ui_format_shortcuts s 'Save or replace' r 'Reveal once' d Remove q Back)${C_RESET:-}"
	[[ "$output" == "${C_CYAN}s${C_RESET} Save or replace   ${C_CYAN}r${C_RESET} Reveal once   ${C_CYAN}d${C_RESET} Remove   ${C_CYAN}q${C_RESET} Back${C_RESET}" ]]
}

test_progress_animation_stays_out_of_the_log() (
	# Install output goes through tee, so anything written to stdout lands in
	# the log as well as on screen. The animation is written to the terminal
	# instead: a log full of spinner frames would be worse than no spinner.
	local out="$TEST_HARNESS_ROOT/spinner.tty" logged="$TEST_HARNESS_ROOT/spinner.log"
	: >"$out"

	DOTFILES_TTY_OUTPUT="$out" bash -c '
		source "'"$DOTFILES_SHARED_LIB"'/tui/colors.sh"
		source "'"$DOTFILES_SHARED_LIB"'/tui/tty.sh"
		source "'"$REPO_DIR"'/scripts/lib/installers/logging.sh"
		colors_clear_palette
		log_step "Install something slow"
		sleep 0.4
		log_ok "installed"
	' >"$logged" 2>&1

	# The log reads as it always did.
	[[ "$(grep -c "^  \[STEP\] Install something slow$" "$logged")" -eq 1 ]] || return 1
	[[ "$(grep -c "^  \[OK\] installed$" "$logged")" -eq 1 ]] || return 1
	grep -q '⠋\|⠙\|⠹\|⠸\|⠼\|⠴\|⠦\|⠧\|⠇\|⠏' "$logged" && {
		printf 'animation frames reached the log\n' >&2
		return 1
	}

	# Every frame leaves the cursor at column 0. A tool that prints to stdout
	# mid-step then overwrites the animation from the left instead of welding
	# itself to the end of the step name, which is how a stray container id
	# arrived as "...with requested image1ecaa0f4c86...".
	# Each frame is followed by a carriage return, so the text never sits under
	# the cursor waiting to be appended to.
	local frames
	frames="$(cat "$out")"
	# Two carriage returns: the frame's own, then the next frame's. One alone
	# would mean the text was left sitting under the cursor.
	[[ "$frames" == *"Install something slow"$'\r\r'* ]] || {
		printf 'the animation does not park the cursor at column 0\n' >&2
		return 1
	}
	# And the last thing written is the erase, not a frame.
	[[ "$frames" == *$'\r\033[K' ]] || return 1

	# A rule separates one component's output from the next.
	local rule
	rule="$(NO_COLOR=1 log_component_rule)"
	[[ "$rule" =~ ^\ \ -+$ ]] || return 1

	# A run with no terminal has no animation and no complaint about it.
	local quiet="$TEST_HARNESS_ROOT/spinner-quiet.log"
	DOTFILES_TTY_OUTPUT=/dev/null DOTFILES_NO_PROGRESS_ANIMATION=1 bash -c '
		source "'"$DOTFILES_SHARED_LIB"'/tui/colors.sh"
		source "'"$DOTFILES_SHARED_LIB"'/tui/tty.sh"
		source "'"$REPO_DIR"'/scripts/lib/installers/logging.sh"
		colors_clear_palette
		log_step "Install something"
		log_ok "installed"
	' >"$quiet" 2>&1
	[[ "$(wc -l <"$quiet")" -eq 2 ]]
)

test_table_padding_survives_a_non_utf8_locale() (
	# ${#text} counts bytes unless the locale is UTF-8, so under LC_ALL=C an
	# em-dash cost three columns instead of one and the Bash renderer's rows
	# landed two short of the terminal.
	local width
	width="$(
		LC_ALL=C NO_COLOR=1 DOTFILES_PY_SERVICE=0 DOTFILES_REPORT_COLS=80 \
			bash -c '
				REPO_DIR="'"$REPO_DIR"'"
				source "$REPO_DIR/tests/lib/dotfiles_env.sh" >/dev/null 2>&1
				_collect_check_rows() { printf "%s\n" "Cursor CLI|2026.07.09-a3815c0|—|up to date"; }
				print_report_table
			' 2>/dev/null | grep -F 'Cursor CLI' | head -n1 | wc -m
	)"
	# wc -m counts the trailing newline.
	[[ "$width" -eq 81 ]]
)

expect_success 'the closing line says how it went, in colour' test_the_closing_line_says_how_it_went_in_colour
expect_success 'the shell notice waits for a reason to print' test_the_shell_notice_waits_for_a_reason
expect_success 'the shell notice needs changed shell files' test_the_shell_notice_needs_changed_shell_files
expect_success 'install legend uses semantic status colors' test_install_legend_uses_status_colors
expect_success 'progress animation stays out of the log' test_progress_animation_stays_out_of_the_log
expect_success 'install status markers use semantic colors' test_install_status_markers_use_semantic_colors
expect_success 'confirmation hint colors its action keys' test_confirm_hint_uses_colored_action_keys
expect_success 'install confirmation prompt colors full action text' test_install_confirm_prompt_colors_full_action_text
expect_success 'shortcut labels use normal text intensity' test_shortcut_hint_keeps_labels_undimmed
expect_success 'table padding survives a non-UTF-8 locale' test_table_padding_survives_a_non_utf8_locale

finish_tests
