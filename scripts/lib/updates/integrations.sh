# shellcheck shell=bash
# Tool discovery and version reading are shared with the status probes.
if ! declare -F tool_resolve >/dev/null 2>&1; then
	# shellcheck source=scripts/lib/tool_resolve.sh
	source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/tool_resolve.sh"
fi

# --- Cursor CLI ---
cursor_installed_version() {
	local binary raw
	binary="$(tool_resolve 'agent cursor-agent')" || {
		echo "$NOT_INSTALLED"
		return
	}
	raw="$(tool_version_raw "$binary" --version)" || {
		echo installed
		return
	}
	printf '%s\n' "${raw%%$'\n'*}"
}

cursor_is_installed() {
	tool_resolve 'agent cursor-agent' >/dev/null 2>&1
}

# Cursor publishes no queryable "latest" version, so this probe never reports an
# upgrade and always returns nonzero (no upgrade available).
check_cursor_cli() {
	local installed action
	installed="$(cursor_installed_version)"
	if cursor_is_installed; then
		action="$UPDATE_CHECK_UNKNOWN"
	else
		action="$UPDATE_CHECK_SKIP"
	fi
	printf '%s|%s|%s|%s\n' "Cursor CLI" "$installed" "—" "$action"
	return 1
}

upgrade_cursor_cli() {
	local executable='' update_rc=0 fallback_rc=0 before after
	# Through the resolver, which rejects Windows interop paths and covers the
	# ~/.local/bin fallback. `cursor` is not a candidate at all: it is the
	# editor launcher, and appendWindowsPath resolves it to the Windows app, so
	# `"$executable" update` opened the Cursor IDE on the operator's desktop
	# instead of updating the CLI.
	executable="$(tool_resolve 'agent cursor-agent')" || executable=''
	if [[ -z "$executable" ]]; then
		log_skip "Cursor CLI not installed"
		upgrade_result_set skipped
		return 0
	fi
	if cursor_cli_is_grok; then
		log_skip "Cursor CLI moved to Grok Build, which updates itself"
		upgrade_result_set skipped
		return 0
	fi
	# Discarded rather than quieted: this failure is one the step handles, and
	# _run_quiet_command prints the whole captured output when a command fails.
	# An "unauthenticated" error block above a step that went on to reinstall
	# successfully reads as a broken run. The warning below carries the status,
	# and a fallback that also fails prints its own output.
	before="$(cursor_installed_version)"
	# The channel keeps the Cursor CLI, also in later sessions; without it Cursor
	# may move an account to Grok Build by itself. Moving stays possible with
	# `cursor-agent update --channel grok`.
	"$executable" update --channel cursor >/dev/null 2>&1 || update_rc=$?
	if [[ $update_rc -eq 0 ]]; then
		_upgrade_report_version_change 'Cursor CLI' "$before" "$(cursor_installed_version)"
		return 0
	fi
	log_warn "Cursor CLI self-update failed (exit $update_rc); retrying with the official installer"
	log_step 'Reinstall Cursor CLI from the official installer'
	run_vendor_shell_installer 'https://cursor.com/install' 'Cursor CLI' || fallback_rc=$?
	[[ $fallback_rc -eq 0 ]] || return "$fallback_rc"
	log_ok "Cursor CLI reinstalled ($(cursor_installed_version))"
	upgrade_result_set recovered
}

# --- Codex CLI ---
CODEX_RELEASE_VERSION_REGEX='^[0-9]+\.[0-9]+\.[0-9]+(-alpha(\.[0-9]+){0,2}|-beta(\.[0-9]+)?)?$'

codex_release_version_is_valid() {
	[[ "$1" =~ $CODEX_RELEASE_VERSION_REGEX ]]
}

codex_installed_version() {
	local binary raw
	binary="$(codex_visible_install_path)"
	codex_path_is_standalone_owned "$binary" || {
		echo "$NOT_INSTALLED"
		return
	}
	raw="$(tool_version_raw "$binary" --version)" || {
		echo installed
		return
	}
	printf '%s\n' "${raw%%$'\n'*}"
}

codex_version_number() {
	local line word
	local -a words=()
	line="${1:-}"
	line="${line%%$'\n'*}"
	read -r -a words <<<"$line"
	for word in "${words[@]}"; do
		if codex_release_version_is_valid "$word"; then
			printf '%s\n' "$word"
			return 0
		fi
	done
	return 1
}

codex_latest_channel_json() {
	curl -fsSL --proto '=https' --tlsv1.2 'https://releases.openai.com/codex/channels/latest'
}

codex_available_version() {
	local json tag version
	json="$(codex_latest_channel_json 2>/dev/null)" || {
		printf '%s\n' '—'
		return 0
	}
	tag="$(python3 -c 'import json, sys; print(json.load(sys.stdin).get("tag_name", ""))' <<<"$json" 2>/dev/null)" || {
		printf '%s\n' '—'
		return 0
	}
	[[ "$tag" == rust-v* ]] || {
		printf '%s\n' '—'
		return 0
	}
	version="${tag#rust-v}"
	if codex_release_version_is_valid "$version"; then
		printf '%s\n' "$version"
	else
		printf '%s\n' '—'
	fi
}

codex_semver_compare() {
	local left="$1" right="$2" left_core right_core left_pre='' right_pre=''
	local -a left_parts right_parts left_ids right_ids
	local i left_number right_number left_rank right_rank
	codex_release_version_is_valid "$left" && codex_release_version_is_valid "$right" || return 2

	left_core="${left%%-*}"
	right_core="${right%%-*}"
	[[ "$left" == *-* ]] && left_pre="${left#*-}"
	[[ "$right" == *-* ]] && right_pre="${right#*-}"
	IFS='.' read -r -a left_parts <<<"$left_core"
	IFS='.' read -r -a right_parts <<<"$right_core"
	for i in 0 1 2; do
		left_number=$((10#${left_parts[$i]}))
		right_number=$((10#${right_parts[$i]}))
		if ((left_number < right_number)); then
			printf '%s\n' -1
			return 0
		fi
		if ((left_number > right_number)); then
			printf '%s\n' 1
			return 0
		fi
	done

	if [[ -z "$left_pre" && -z "$right_pre" ]]; then
		printf '%s\n' 0
		return 0
	fi
	if [[ -z "$left_pre" ]]; then
		printf '%s\n' 1
		return 0
	fi
	if [[ -z "$right_pre" ]]; then
		printf '%s\n' -1
		return 0
	fi
	IFS='.' read -r -a left_ids <<<"$left_pre"
	IFS='.' read -r -a right_ids <<<"$right_pre"
	[[ "${left_ids[0]}" == alpha ]] && left_rank=0 || left_rank=1
	[[ "${right_ids[0]}" == alpha ]] && right_rank=0 || right_rank=1
	if ((left_rank < right_rank)); then
		printf '%s\n' -1
		return 0
	fi
	if ((left_rank > right_rank)); then
		printf '%s\n' 1
		return 0
	fi
	for ((i = 1; i < ${#left_ids[@]} && i < ${#right_ids[@]}; i++)); do
		left_number=$((10#${left_ids[$i]}))
		right_number=$((10#${right_ids[$i]}))
		if ((left_number < right_number)); then
			printf '%s\n' -1
			return 0
		fi
		if ((left_number > right_number)); then
			printf '%s\n' 1
			return 0
		fi
	done
	if ((${#left_ids[@]} < ${#right_ids[@]})); then
		printf '%s\n' -1
		return 0
	fi
	if ((${#left_ids[@]} > ${#right_ids[@]})); then
		printf '%s\n' 1
		return 0
	fi
	printf '%s\n' 0
}

check_codex_cli() {
	local state installed available installed_number comparison action upgradable=0
	state="$(codex_cli_install_state)" || state=absent
	case "$state" in
	standalone | standalone-not-on-path)
		installed="$(codex_installed_version)"
		available="$(codex_available_version)"
		installed_number="$(codex_version_number "$installed" 2>/dev/null || true)"
		if [[ "$available" == '—' || -z "$installed_number" ]]; then
			action="$UPDATE_CHECK_UNKNOWN"
		elif comparison="$(codex_semver_compare "$installed_number" "$available")"; then
			if ((comparison < 0)); then
				action="$UPDATE_CHECK_UPGRADE"
				upgradable=1
			else
				action="$UPDATE_CHECK_CURRENT"
			fi
		else
			available='—'
			action="$UPDATE_CHECK_UNKNOWN"
		fi
		;;
	absent)
		installed="$NOT_INSTALLED"
		available='—'
		action="$UPDATE_CHECK_SKIP"
		;;
	external)
		installed='external installation'
		available='—'
		action="$UPDATE_CHECK_EXTERNAL"
		;;
	standalone-shadowed)
		installed='standalone shadowed'
		available='—'
		action="$UPDATE_CHECK_EXTERNAL"
		;;
	*)
		installed="$NOT_INSTALLED"
		available='—'
		action="$UPDATE_CHECK_SKIP"
		;;
	esac
	printf '%s|%s|%s|%s\n' "Codex CLI" "$installed" "$available" "$action"
	[[ $upgradable -eq 1 ]]
}

upgrade_codex_cli() {
	local state before after active available before_number after_number comparison
	state="$(codex_cli_install_state)" || state=absent
	case "$state" in
	standalone | standalone-not-on-path)
		before="$(codex_installed_version)"
		available="$(codex_available_version)" || available='—'
		before_number="$(codex_version_number "$before" 2>/dev/null || true)"
		if [[ -n "$before_number" ]] && comparison="$(codex_semver_compare "$before_number" "$available")" && ((comparison >= 0)); then
			log_skip "Codex CLI already up to date ($before)"
			upgrade_result_set already-current
			return 0
		fi
		codex_sync_standalone || return $?
		after="$(codex_installed_version)"
		if codex_release_version_is_valid "$available"; then
			after_number="$(codex_version_number "$after" 2>/dev/null || true)"
			if ! comparison="$(codex_semver_compare "$after_number" "$available")" || ((comparison < 0)); then
				log_warn "Codex CLI installer did not reach $available (reported: ${after:-unknown})"
				return 1
			fi
		fi
		# The vendor installer's own narration is captured, so this step has to
		# say what happened or it prints a section heading and nothing under it,
		# which reads as a step that died.
		if [[ "$before" != "$after" ]]; then
			log_ok "Codex CLI updated to ${after:-unknown}"
			upgrade_result_set updated
		else
			log_skip "Codex CLI already up to date (${after:-unknown})"
			upgrade_result_set checked-no-change
		fi
		;;
	absent)
		log_skip "Codex CLI standalone is not installed"
		upgrade_result_set skipped
		;;
	external | standalone-shadowed)
		active="$(codex_active_command 2>/dev/null || true)"
		log_skip "Codex CLI is externally managed or shadowed: ${active:-unknown} (see README.md#codex-cli-migration)"
		upgrade_result_set skipped
		;;
	*)
		log_skip "Codex CLI installation state is unknown"
		upgrade_result_set skipped
		;;
	esac
}

# --- Claude CLI ---
claude_installed_version() {
	local binary raw
	binary="$(tool_resolve claude)" || {
		echo "$NOT_INSTALLED"
		return
	}
	raw="$(tool_version_raw "$binary" --version)" || {
		echo installed
		return
	}
	printf '%s\n' "${raw%%$'\n'*}"
}

check_claude_cli() {
	local installed available action upgradable=0
	installed="$(claude_installed_version)"
	if [[ "$installed" == "$NOT_INSTALLED" ]]; then
		available="—"
		action="$UPDATE_CHECK_SKIP"
	else
		available="—"
		action="$UPDATE_CHECK_UNKNOWN"
	fi
	printf '%s|%s|%s|%s\n' "Claude CLI" "$installed" "$available" "$action"
	[[ $upgradable -eq 1 ]]
}

upgrade_claude_cli() {
	local executable=''
	# Same resolver, same reason: a Windows Claude on PATH would be updated
	# instead of the Linux one, or launched.
	executable="$(tool_resolve 'claude')" || executable=''
	if [[ -z "$executable" ]]; then
		log_skip "Claude CLI not installed"
		upgrade_result_set skipped
		return 0
	fi
	local before
	before="$(claude_installed_version)"
	_run_quiet_command 'claude update' "$executable" update || return $?
	_upgrade_report_version_change 'Claude CLI' "$before" "$(claude_installed_version)"
}

# --- lazygit ---
lazygit_installed_version() {
	local binary raw version
	binary="$(tool_resolve lazygit)" || {
		echo "$NOT_INSTALLED"
		return
	}
	raw="$(tool_version_raw "$binary" --version)" || {
		echo installed
		return
	}
	version="$(grep -oP 'version=\K[0-9.]+' <<<"$raw" | head -n1 || true)"
	printf '%s\n' "${version:-${raw%%$'\n'*}}"
}

check_lazygit() {
	local installed latest available action upgradable=0
	installed="$(lazygit_installed_version)"
	if [[ "$installed" == "$NOT_INSTALLED" ]]; then
		available="—"
		action="$UPDATE_CHECK_SKIP"
	elif ! lazy_cli_is_dotfiles_owned lazygit; then
		available="—"
		action="$UPDATE_CHECK_EXTERNAL"
	else
		if ! latest="$(_github_latest_version jesseduffield/lazygit)"; then
			latest=''
		fi
		available="${latest:-—}"
		if [[ -z "$latest" ]]; then
			action="$UPDATE_CHECK_UNKNOWN"
		elif _version_gt "$latest" "$installed"; then
			action="$UPDATE_CHECK_UPGRADE"
			upgradable=1
		else
			action="$UPDATE_CHECK_CURRENT"
		fi
	fi
	printf '%s|%s|%s|%s\n' "lazygit" "$installed" "$available" "$action"
	[[ $upgradable -eq 1 ]]
}

upgrade_lazygit() {
	if ! lazy_cli_command lazygit >/dev/null 2>&1; then
		log_skip "lazygit not installed"
		upgrade_result_set skipped
		return 0
	fi
	if ! lazy_cli_is_dotfiles_owned lazygit; then
		log_skip "lazygit is externally managed; preserving it"
		upgrade_result_set skipped
		return 0
	fi
	local installed latest
	installed="$(lazygit_installed_version)"
	if ! latest="$(_github_latest_version jesseduffield/lazygit)"; then
		latest=''
	fi
	if [[ -z "$latest" ]]; then
		log_warn "Could not check the latest lazygit release; preserving the installed binary"
		upgrade_result_set failed
		return 1
	fi
	if [[ -n "$installed" ]] && _version_gt "$latest" "$installed"; then
		install_lazygit_from_github || return $?
		upgrade_result_set updated
	else
		log_skip "lazygit already up to date (${installed})"
		upgrade_result_set already-current
	fi
}

# --- lazydocker ---
lazydocker_installed_version() {
	local binary raw version
	binary="$(tool_resolve lazydocker)" || {
		echo "$NOT_INSTALLED"
		return
	}
	raw="$(tool_version_raw "$binary" --version)" || {
		echo "$NOT_INSTALLED"
		return
	}
	version="$(grep -oE '[0-9]+\.[0-9]+\.[0-9]+' <<<"$raw" | head -n1 || true)"
	printf '%s\n' "${version:-$NOT_INSTALLED}"
}

check_lazydocker() {
	local installed latest available action upgradable=0
	installed="$(lazydocker_installed_version)"
	if [[ "$installed" == "$NOT_INSTALLED" ]]; then
		available="—"
		action="$UPDATE_CHECK_SKIP"
	elif ! lazy_cli_is_dotfiles_owned lazydocker; then
		available="—"
		action="$UPDATE_CHECK_EXTERNAL"
	else
		if ! latest="$(_github_latest_version jesseduffield/lazydocker)"; then
			latest=''
		fi
		available="${latest:-—}"
		if [[ -z "$latest" ]]; then
			action="$UPDATE_CHECK_UNKNOWN"
		elif _version_gt "$latest" "$installed"; then
			action="$UPDATE_CHECK_UPGRADE"
			upgradable=1
		else
			action="$UPDATE_CHECK_CURRENT"
		fi
	fi
	printf '%s|%s|%s|%s\n' "lazydocker" "$installed" "$available" "$action"
	[[ $upgradable -eq 1 ]]
}

upgrade_lazydocker() {
	if ! lazy_cli_command lazydocker >/dev/null 2>&1; then
		log_skip "lazydocker not installed"
		upgrade_result_set skipped
		return 0
	fi
	if ! lazy_cli_is_dotfiles_owned lazydocker; then
		log_skip "lazydocker is externally managed; preserving it"
		upgrade_result_set skipped
		return 0
	fi
	local installed latest
	installed="$(lazydocker_installed_version)"
	if ! latest="$(_github_latest_version jesseduffield/lazydocker)"; then
		latest=''
	fi
	if [[ -z "$latest" ]]; then
		log_warn "Could not check the latest lazydocker release; preserving the installed binary"
		upgrade_result_set failed
		return 1
	fi
	if [[ -n "$installed" ]] && _version_gt "$latest" "$installed"; then
		install_lazydocker_from_github || return $?
		upgrade_result_set updated
	else
		log_skip "lazydocker already up to date (${installed})"
		upgrade_result_set already-current
	fi
}

# --- Ubuntu Sans Mono fonts — opt-in ---
ubuntu_sans_mono_installed_version() {
	local font_dir
	font_dir="$(ubuntu_sans_mono_font_dir)"
	if [[ -d "$font_dir" ]] && compgen -G "${font_dir}/*.ttf" >/dev/null 2>&1; then
		if [[ ! -L "$font_dir" && -f "${font_dir}/.version" && ! -L "${font_dir}/.version" ]]; then
			cat "${font_dir}/.version"
		else
			echo "installed"
		fi
	else
		echo "$NOT_INSTALLED"
	fi
}

ubuntu_sans_mono_latest_version() {
	_github_latest_version canonical/Ubuntu-Sans-Mono-fonts
}

check_ubuntu_sans_mono() {
	_version_check_row "Ubuntu Sans Mono fonts" "$(ubuntu_sans_mono_installed_version)" \
		"$(ubuntu_sans_mono_latest_version 2>/dev/null || true)"
}

upgrade_ubuntu_sans_mono() {
	local installed latest
	installed="$(ubuntu_sans_mono_installed_version)"
	if ! _update_version_is_comparable "$installed"; then
		log_skip "No versioned Ubuntu Sans Mono installation to update"
		upgrade_result_set skipped
		return 0
	fi
	latest="$(ubuntu_sans_mono_latest_version 2>/dev/null || true)"
	if ! _update_version_is_comparable "$latest"; then
		log_warn "Could not check the Ubuntu Sans Mono release (GitHub API); keeping ${installed}"
		upgrade_result_set checked-no-change
		return 0
	fi
	if ! _version_gt "$latest" "$installed"; then
		install_ubuntu_sans_mono_windows "$(ubuntu_sans_mono_font_dir)" --quiet-current || return $?
		log_skip "Ubuntu Sans Mono fonts already up to date (${installed})"
		upgrade_result_set already-current
		return 0
	fi
	install_ubuntu_sans_mono_fonts --replace || return $?
	upgrade_result_set updated
}
