# shellcheck shell=bash
# shellcheck disable=SC2034  # repo_result is populated through a nameref by repo_update_run.
# Repository-first update orchestration and fixed-width update reports.
# Depends on update_components.sh and repo_update.sh.

if ! declare -F py_service_available >/dev/null 2>&1; then
	if [[ -z "${DOTFILES_SHARED_LIB:-}" ]]; then
		# shellcheck source=scripts/lib/shared_resolve.sh
		source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/shared_resolve.sh"
		dotfiles_shared_require "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)" || return 1
	fi
	# shellcheck source=/dev/null
	source "$DOTFILES_SHARED_LIB/py_service.sh"
fi

_color_action() {
	case "$1" in
	refresh\ on\ apply) _colors_wrap "${C_YELLOW:-}" "$1" ;;
	externally\ managed) _colors_wrap "${C_DIM:-}" "$1" ;;
	*) status_color_action "$1" ;;
	esac
}
_color_result() {
	case "$1" in
	updated | already\ current | checked/no\ change) _colors_wrap "${C_GREEN:-}" "$1" ;;
	recovered) _colors_wrap "${C_YELLOW:-}" "$1" ;;
	not\ run) _colors_wrap "${C_DIM:-}" "$1" ;;
	*) status_color_result "$1" ;;
	esac
}

_check_state_display() {
	case "$1" in
	upgrade) printf 'upgrade\n' ;;
	current) printf 'up to date\n' ;;
	unknown) printf 'latest unchecked\n' ;;
	refresh-required) printf 'refresh on apply\n' ;;
	external) printf 'externally managed\n' ;;
	skip) printf 'skip\n' ;;
	*) printf '%s\n' "$1" ;;
	esac
}

_upgrade_result_display() {
	case "$1" in
	already-current) printf 'already current\n' ;;
	checked-no-change) printf 'checked/no change\n' ;;
	not-run) printf 'not run\n' ;;
	*) printf '%s\n' "$1" ;;
	esac
}

# Several checks hit the network (npm view, GitHub releases), so run them
# concurrently. Output order still follows UPDATE_STEP_KEYS, so the report is
# deterministic. dotfiles_repo_status reads an already-collected nameref and
# takes the repo result name.
_collect_check_rows() {
	local repo_result_name="${1:-}"
	# Without nvm this fails, and errexit would end the collection with no rows.
	_load_nvm || true
	local key fn
	local -a probes=()
	for key in "${UPDATE_STEP_KEYS[@]}"; do
		fn="${UPDATE_STEP_CHECK[$key]}"
		if [[ "$fn" == dotfiles_repo_status ]]; then
			probes+=("$(printf '%s %q' "$fn" "$repo_result_name")")
		else
			probes+=("$fn")
		fi
	done
	run_probes_parallel '' "${probes[@]}"
}

_load_update_rows() {
	local output_name="$1" repo_result_name="${2:-}" snapshot_name="${3:-}"
	local -n output_rows="$output_name"
	if [[ -n "$snapshot_name" ]]; then
		local -n snapshot_rows="$snapshot_name"
		output_rows=("${snapshot_rows[@]}")
	else
		mapfile -t output_rows < <(_collect_check_rows "$repo_result_name")
	fi
}

_print_update_table_header() {
	local last_col="$1"
	local -a widths=()
	rt_four_column_widths widths
	rt_print_four_column_header \
		"${widths[0]}" component \
		"${widths[1]}" installed \
		"${widths[2]}" available \
		"${widths[3]}" "$last_col"
}

_print_check_table_row() {
	local component="$1"
	local installed="$2"
	local available="$3"
	local last_col="$4"
	local color_fn="$5"
	local -a widths=()
	rt_four_column_widths widths

	case "$color_fn" in
	result) color_fn=_color_result ;;
	*) color_fn=_color_action ;;
	esac
	rt_print_four_column_row \
		"${widths[0]}" "$component" \
		"${widths[1]}" "$installed" \
		"${widths[2]}" "$available" \
		"${widths[3]}" "$last_col" '' "$color_fn"
}

# follow_up: what happens after this report.
#
#   advise -- nothing does; the reader has to run the command themselves.
#   apply  -- the upgrade is the next thing on screen.
#
# It said "run `dotfiles update` to apply" in both cases, which inside a
# `dotfiles update` run told the operator to do the thing the run was already
# doing two headers later.
print_report_table() {
	local repo_result_name="${1:-}"
	local snapshot_name="${2:-}"
	local follow_up="${3:-advise}"
	local -a rows=()
	local row component installed available state display
	local upgrade_count=0 remaining_count=0

	_load_update_rows rows "$repo_result_name" "$snapshot_name"

	for row in "${rows[@]}"; do
		IFS='|' read -r component installed available state <<<"$row"
		[[ -n "$component" ]] || continue
		case "$state" in
		upgrade) ((++upgrade_count)) ;;
		unknown | refresh-required) ((++remaining_count)) ;;
		esac
	done

	# Every rt_* helper settles the palette first, but this header prints before
	# the first one runs, so it emitted raw escapes under NO_COLOR while the
	# table underneath came out plain. Same predicate, same place in the order.
	_rt_ensure_colors

	rt_print_header 'Update report' 'Dotfiles › Update › Report'
	# ADR-0001: the layout moved to Python. The title above and the summary
	# sentences below stay here -- they are phrasing, not layout, and the seam
	# holds if the caller keeps owning what it says while the renderer owns how
	# the columns line up. Width and colour are passed in for the same reason.
	if py_service_available; then
		local -a render_rows=()
		for row in "${rows[@]}"; do
			IFS='|' read -r component installed available state <<<"$row"
			[[ -n "$component" ]] || continue
			display="$(_check_state_display "$state")"
			render_rows+=("${component}|${installed}|${available}|${display}")
		done
		local -a render_args=(--cols "$(rt_report_columns)" --four-column)
		[[ -n "${C_RESET:-}" ]] && render_args+=(--color)
		# Process substitution rather than a pipeline: bash closes coprocess
		# descriptors in pipeline children. See py_service.sh in dotfiles-shared.
		py_service_call render "${render_args[@]}" < <(printf '%s\n' "${render_rows[@]}")
	else
		_print_update_table_header action

		for row in "${rows[@]}"; do
			IFS='|' read -r component installed available state <<<"$row"
			[[ -n "$component" ]] || continue
			display="$(_check_state_display "$state")"
			_print_check_table_row "$component" "$installed" "$available" "$display" action
		done
	fi

	# "1 checks or refreshes remain" read as a typo on every single-item run.
	local remaining_phrase
	if ((remaining_count == 1)); then
		remaining_phrase='1 check or refresh remains'
	else
		remaining_phrase="${remaining_count} checks or refreshes remain"
	fi

	printf '\n  '
	if [[ $upgrade_count -eq 0 && $remaining_count -eq 0 ]]; then
		printf '%s0 verified updates%s — everything verified current.\n' "$C_GREEN" "$C_RESET"
	elif [[ $upgrade_count -eq 0 ]]; then
		# White, not yellow. Yellow means "needs attention" everywhere else in
		# both products, and a count of what is still to be checked is a fact
		# about the report above it, not a warning about the machine. The
		# all-clear above stays green, which is a verdict.
		printf '%s0 verified updates; %s.%s\n' \
			"$C_WHITE" "$remaining_phrase" "$C_RESET"
	else
		# shellcheck disable=SC2016  # Backticks are literal documentation formatting.
		printf '%s%d verified update%s available' \
			"$C_YELLOW" "$upgrade_count" "$([[ $upgrade_count -eq 1 ]] && echo '' || echo 's')"
		if [[ $remaining_count -gt 0 ]]; then
			printf '; %s' "$remaining_phrase"
		fi
		if [[ "$follow_up" == apply ]]; then
			printf '.%s\n' "$C_RESET"
		else
			# shellcheck disable=SC2016  # Backticks are literal documentation formatting.
			printf '%s — run `%sdotfiles update%s` to apply.\n' \
				"$C_RESET" "$C_BOLD" "$C_RESET"
		fi
	fi
	# No trailing blank: rt_print_header opens with one, and the two together
	# left a two-line gap above "=== Updating ===".
}

print_upgrade_summary() {
	local repo_result_name="${1:-}"
	local snapshot_name="${2:-}"
	local -a rows=()
	local row component installed available _state result display
	local updated_count=0 current_count=0 checked_count=0 recovered_count=0
	local skipped_count=0 fail_count=0 not_run_count=0

	_load_update_rows rows "$repo_result_name" "$snapshot_name"

	rt_print_header 'Update summary' 'Dotfiles › Update › Summary'
	_print_update_table_header result

	for row in "${rows[@]}"; do
		IFS='|' read -r component installed available _state <<<"$row"
		[[ -n "$component" ]] || continue
		result="${UPGRADE_STEP_RESULT[$component]:-}"
		if [[ -z "$result" ]]; then
			case "$component" in
			"dotfiles repo") result="$UPGRADE_RESULT_CHECKED_NO_CHANGE" ;;
			*) result="$UPGRADE_RESULT_NOT_RUN" ;;
			esac
		fi
		case "$result" in
		updated) ((++updated_count)) ;;
		already-current) ((++current_count)) ;;
		checked-no-change) ((++checked_count)) ;;
		recovered) ((++recovered_count)) ;;
		skipped) ((++skipped_count)) ;;
		failed) ((++fail_count)) ;;
		not-run) ((++not_run_count)) ;;
		esac
		case "$component:$result" in
		"Node.js (nvm):recovered" | "Node.js (nvm):updated") installed="$(node_installed_version)" ;;
		"GitHub CLI (local):updated") installed="$(_gh_local_state)" && installed="${installed%%|*}" ;;
		npm:updated) installed="$(npm_installed_version)" ;;
		esac
		display="$(_upgrade_result_display "$result")"
		_print_check_table_row "$component" "$installed" "$available" "$display" result
	done

	printf '\n  '
	[[ $fail_count -eq 0 ]] && printf '%s' "$C_GREEN" || printf '%s' "$C_RED"
	printf 'Update finished%s — %d updated; %d already current; %d checked/no change; %d recovered; %d skipped; %d failed; %d not run.\n' \
		"$C_RESET" "$updated_count" "$current_count" "$checked_count" "$recovered_count" \
		"$skipped_count" "$fail_count" "$not_run_count"
}

# --- Subcommands ---
# Through the shared TTY adapter rather than stdin. `dotfiles update` runs as a
# child of a piped bootstrap, where a bare read hit EOF and answered its own
# question: the prompt and "skipped" landed on one line and every downstream
# upgrade was declined by something nobody typed.
_dotfiles_confirm() {
	local prompt="$1" answer=''
	# White, for the same reason the count above it is: a question is not a
	# warning, and yellow is what this product uses to say something needs
	# attention.
	read_tty_line answer "$(printf '  %s%s%s [y/N]: ' "$C_WHITE" "$prompt" "$C_RESET")" || return 1
	case "$answer" in y | Y | yes | YES) return 0 ;; *) return 1 ;; esac
}

# Used when the caller already carries the operator's approval, so no prompt is
# reachable and none is printed.
_dotfiles_approve() { return 0; }

_dotfiles_confirm_repo_update() {
	local _event="$1" prompt="$2"
	_dotfiles_confirm "$prompt"
}

_update_apt_packages() {
	command -v apt-get >/dev/null 2>&1 || {
		log_skip 'apt-get not found'
		upgrade_result_set skipped
		return 0
	}
	apt_check_sudo_compatibility || return $?
	local pending
	pending="$(apt_upgradable_count)"
	# Through the quiet wrapper, like the install path: a 140-package upgrade
	# prints several hundred lines of dpkg unpacking, which buried every other
	# phase of the run. A failure still prints its whole output.
	if ((pending > 0)); then
		log_step "Apply ${pending} package upgrade(s)"
	fi
	_run_quiet_command 'apt upgrade' sudo apt-get -qq -o Dpkg::Use-Pty=0 -o DPkg::Lock::Timeout=600 upgrade -y || return $?
	if ((pending > 0)); then
		log_ok "Upgraded ${pending} package(s)"
		# Not checked-no-change: the summary reported "no change" for a run that
		# had just replaced 140 packages, and hiding the dpkg output would have
		# left that line as the only thing the operator saw.
		upgrade_result_set updated
		return 0
	fi
	# Says so rather than printing nothing: a heading with no lines under it
	# reads as a step that died, and this one is silent precisely when it had
	# the least to do.
	log_skip 'No apt packages to upgrade'
	upgrade_result_set checked-no-change
}

_apply_apt_update_step() {
	_update_apt_packages
}

_apply_repository_update_step() {
	upgrade_result_set checked-no-change
}

# The apt index refresh, before any component step. It is shared work rather
# than one component's, so it gets its own rule and step lines.
_run_apt_index_refresh() {
	apt_check_sudo_compatibility || return $?

	local rc=0 now
	_upgrade_rule_between
	now="${EPOCHSECONDS:-$(date +%s)}"
	if [[ "${DOTFILES_APT_INDEX_REFRESHED_AT:-}" =~ ^[0-9]+$ ]] &&
		((now - DOTFILES_APT_INDEX_REFRESHED_AT < 900)); then
		log_skip 'apt package index already refreshed in this run'
		return 0
	fi
	log_step 'Refresh apt package index'
	_run_quiet_command 'apt-get update' sudo apt-get update -qq || rc=$?
	if ((rc != 0)); then
		_report_command_failure "$rc" 'sudo apt-get update'
		return "$rc"
	fi
	log_ok 'apt package index refreshed'
}

# Steps that ran and failed, as opposed to an update that could not start.
#
# A failed step is a report about one tool, not a reason to abandon whatever the
# caller had queued behind the update: `dotfiles full-update` skipped the entire
# Agentbot half, its postflight, and its timing summary because one GitHub
# download returned 401. Deliberately the same value as the installer's
# DOTFILES_INSTALL_PARTIAL_RC, so a caller has one "finished, needs attention"
# status to recognise rather than two. The repository gate keeps failing with 1:
# continuing from a checkout that could not be updated is not safe.
DOTFILES_UPDATE_PARTIAL_RC=4

# One approved update runs every managed step, including the runtimes and fonts.
_run_update_downstream() {
	local key label apply retry npm_target apt_refresh_rc=0
	UPGRADE_STEP_RESULT=()
	UPGRADE_STEP_SECONDS=()
	upgrade_section_begin
	update_step_registry_validate || {
		_err 'Invalid update-step registry.'
		return 1
	}
	if ! comp_uses_homebrew && command -v apt-get >/dev/null 2>&1; then
		_run_apt_index_refresh || apt_refresh_rc=$?
		if [[ $apt_refresh_rc -ne 0 ]]; then
			UPGRADE_STEP_RESULT["${UPDATE_STEP_LABEL[apt]}"]="$UPGRADE_RESULT_FAILED"
			log_component_rule
			return "$DOTFILES_UPDATE_PARTIAL_RC"
		fi
	fi
	for key in "${UPDATE_STEP_KEYS[@]}"; do
		[[ "$key" != repository ]] || continue
		label="${UPDATE_STEP_LABEL[$key]}"
		apply="${UPDATE_STEP_APPLY[$key]}"
		retry="${UPDATE_STEP_RETRY[$key]}"
		if [[ "$key" == npm ]]; then
			npm_target="$(npm_available_version)"
			if npm_version_token_is_safe "$npm_target"; then
				retry="npm install -g npm@${npm_target} --engine-strict --allow-remote=all"
			fi
			_run_upgrade_step "$label" "$retry" "$apply" "$npm_target"
		else
			_run_upgrade_step "$label" "$retry" "$apply"
		fi
	done
	# Closes the last component, so the summary does not start hard against it.
	log_component_rule

	local result failures=0
	for result in "${UPGRADE_STEP_RESULT[@]}"; do [[ "$result" == "$UPGRADE_RESULT_FAILED" ]] && failures=$((failures + 1)); done
	((failures == 0)) || return "$DOTFILES_UPDATE_PARTIAL_RC"
}

# post_repo_fn runs between the repository gate and the downstream updates, so
# a caller can install with the newest checkout already in place and still have
# the update phases follow. Bootstrap and full-update must apply things in the
# same order or they converge on different machine state.
_dotfiles_run_update() {
	local repository_decision_fn="$1" unattended="$2" dry_run="${3:-false}"
	local post_repo_fn="${4:-}" repo_rc=0
	local -A repo_result=()
	local -a observation_rows=()
	dotfiles_repo_gate "$repository_decision_fn" repo_result || repo_rc=$?
	if ((repo_rc == 2)); then
		repo_update_print_changed
		return 2
	fi
	# An operator who said no chose to stop, which is not an error. An
	# unattended run that declined (full-update never replaces local work on
	# its own) did not do what it was asked: 3 tells its caller to stop rather
	# than carry on and report the run complete.
	if repo_update_is_declined repo_result; then
		[[ "$unattended" == true ]] && return 3
		return 0
	fi
	[[ "$repo_rc" -eq 0 ]] || return 1

	if [[ -n "$post_repo_fn" ]]; then
		"$post_repo_fn" || return $?
	fi

	mapfile -t observation_rows < <(_collect_check_rows repo_result)
	# Dry run is the one path here that really does end at the report.
	if [[ "$dry_run" == true ]]; then
		print_report_table repo_result observation_rows advise
	else
		print_report_table repo_result observation_rows apply
	fi
	if [[ "$dry_run" == true ]]; then
		_msg 'Dry run: nothing was changed downstream.'
		return 0
	fi
	# The gap the report used to carry. It belongs to the prompt, not the
	# report: the unattended path has no prompt and follows the report with a
	# header that opens with a blank line of its own.
	[[ "$unattended" == true ]] || printf '\n'
	if [[ "$unattended" != true ]] && ! _dotfiles_confirm "Proceed with $(comp_uses_homebrew && echo Homebrew || echo apt) refresh and downstream updates?"; then
		_msg 'Downstream updates skipped.'
		return 0
	fi
	rt_print_header 'Updating' 'Dotfiles › Update › Updating'
	_log_legend_line
	echo ""
	# One prompt these tools own and can place, rather than sudo's own arriving
	# from inside whichever step needs root first. Same call, same reason, as
	# the install run.
	if ! comp_uses_homebrew && declare -F sudo_prime >/dev/null 2>&1; then
		sudo_prime || true
	fi
	# Started here rather than inside _run_update_downstream: this function
	# owns the summary, so it owns the clock the summary reports, and a caller
	# that replaces the downstream phase does not leave the total unset.
	local downstream_rc=0 upgrade_started
	upgrade_started="$(timing_now_seconds)"
	_run_update_downstream || downstream_rc=$?
	print_upgrade_summary repo_result observation_rows
	# Steps, not components: this run checks and upgrades tools rather than
	# installing them, and calling them components would name the install's
	# units for the update's work.
	TIMING_SUMMARY_NOUN=steps print_timing_summary Update UPGRADE_STEP_SECONDS \
		"$(($(timing_now_seconds) - upgrade_started))"
	return "$downstream_rc"
}

cmd_update() {
	local arg dry_run=false unattended=false
	for arg in "$@"; do
		case "$arg" in
		# Report what would change, then stop before any downstream work.
		--dry-run) dry_run=true ;;
		# Approval already given by the caller: apply every step without asking.
		# Bootstrap uses this so a fresh machine finishes current instead of
		# ending on a list of upgrades nobody applied.
		--yes) unattended=true ;;
		-h | --help)
			cmd_help
			return 0
			;;
		*)
			_err "Unknown option: $arg"
			_msg 'Usage: dotfiles update [--dry-run] [--yes]'
			return 1
			;;
		esac
	done
	if [[ "$unattended" == true ]]; then
		_dotfiles_run_update _dotfiles_approve true "$dry_run"
		return $?
	fi
	_dotfiles_run_update _dotfiles_confirm_repo_update false "$dry_run"
}
