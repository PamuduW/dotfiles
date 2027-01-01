# shellcheck shell=bash
# shellcheck disable=SC2034  # INSTALL_COMPONENT_RESULT is read by the install orchestrator.
# Per-component install dispatch (_comp_install_<id>) and run_install orchestration.

_comp_install_git_identity() {
	apply_git_config
}

_comp_install_system_packages() {
	local tags
	tags="$(comp_package_tags system_packages)"
	if comp_uses_homebrew; then
		# shellcheck disable=SC2086  # Component package tags are an internal word list.
		brew_install_packages $tags
		return
	fi
	# shellcheck disable=SC2086 # Component package tags are an internal word list.
	apt_install_packages $tags || return $?
	post_install_fixes || return $?
	ensure_wslview_browser_in_bashrc || return $?
}

_comp_install_python() {
	local tags
	tags="$(comp_package_tags python)"
	if comp_uses_homebrew; then
		# shellcheck disable=SC2086  # Component package tags are an internal word list.
		brew_install_packages $tags || return $?
		python_libs_install
		return
	fi
	# shellcheck disable=SC2086 # Component package tags are an internal word list.
	apt_install_packages $tags
}

_comp_install_graphify_cli() {
	install_graphify_cli
}

_comp_install_boost_cli() {
	install_boost_cli
}

_comp_install_kubeconform() {
	install_release_cli kubeconform
}

_comp_install_tflint() {
	install_release_cli tflint
}

_comp_install_zizmor() {
	install_release_cli zizmor
}

_comp_install_vale() {
	install_release_cli vale
}

_comp_install_yt_dlp() {
	install_release_cli yt_dlp
}

_comp_install_trivy() {
	install_release_cli trivy
}

_comp_install_infracost() {
	install_release_cli infracost
}

_comp_install_terraform_mcp() {
	install_terraform_mcp
}

_comp_install_markdownlint_cli2() {
	install_npm_cli markdownlint_cli2
}

_comp_install_cspell() {
	install_npm_cli cspell
}

_comp_install_mermaid_cli() {
	install_npm_cli mermaid_cli
}

_comp_install_playwright_cli() {
	install_npm_cli playwright_cli
}

_comp_install_chrome_headless() {
	install_chrome_headless
}

_comp_install_powershell() {
	install_powershell
}

_comp_install_go() {
	install_go_via_asdf
}

_comp_install_github_cli() {
	install_github_cli
}

_comp_install_lazygit() {
	if lazy_cli_command lazygit >/dev/null 2>&1 && skip_unless_forced "lazygit already installed"; then
		return 0
	fi
	install_lazygit_from_github
}

_comp_install_lazydocker() {
	if lazy_cli_command lazydocker >/dev/null 2>&1 && skip_unless_forced "lazydocker already installed"; then
		return 0
	fi
	install_lazydocker_from_github
}

_comp_install_wsl_conf() {
	configure_wsl
}

_comp_install_git_credential() {
	configure_git_settings
}

_comp_install_docker() {
	install_docker
}

_comp_install_portainer() {
	install_portainer
}

_comp_install_nodejs() {
	install_node_via_nvm
}

_comp_install_direnv() {
	install_direnv || return $?
	ensure_direnv_hook_in_bashrc || return $?
}

_comp_install_cursor_cli() {
	install_cursor_cli
}

_comp_install_codex_cli() {
	install_codex_cli
}

_comp_install_claude_cli() {
	install_claude_cli
}

_comp_install_antigravity_cli() {
	install_antigravity_cli
}

_comp_install_ubuntu_sans_mono_fonts() {
	install_ubuntu_sans_mono_fonts
}

_comp_install_obsidian() {
	install_obsidian
}

_comp_install_dotfiles() {
	stow_dotfiles
}

# Components whose installer needs a usable apt or Homebrew index. When the refresh fails
# these cannot honestly be attempted; everything else on the list -- fonts,
# nvm, the vendor CLIs, stow, the config writers -- is untouched by it.
INSTALL_PACKAGE_INDEX_COMPONENTS=(system_packages python powershell docker)

_install_needs_package_index() {
	local key="$1" needed
	for needed in "${INSTALL_PACKAGE_INDEX_COMPONENTS[@]}"; do
		[[ "$key" == "$needed" ]] && return 0
	done
	return 1
}

_run_install_preamble() {
	if comp_uses_homebrew; then
		is_on system_packages || is_on python || is_on powershell || is_on docker || is_on obsidian || return 0
		log_step 'Refresh Homebrew index'
		if ! _run_quiet_command 'Homebrew index refresh' brew_refresh_index; then
			log_warn 'Homebrew index refresh failed'
			return 1
		fi
		log_ok 'Homebrew index refreshed'
		declare -F log_component_rule >/dev/null 2>&1 && log_component_rule
	elif is_on system_packages || is_on python || is_on powershell; then
		log_step "Refresh apt indexes"
		if _run_quiet_command "apt indexes refresh" sudo apt-get update -qq; then
			# The update phase of the same run reads this instead of refreshing
			# the same indexes again.
			export DOTFILES_APT_INDEX_REFRESHED_AT="${EPOCHSECONDS:-$(date +%s)}"
			log_ok "apt indexes refreshed"
		else
			log_warn "apt indexes refresh failed"
			return 1
		fi
		# This is the run's own work, not the first component's. Without the
		# rule the index refresh sat inside the first component's block and
		# read as part of it.
		declare -F log_component_rule >/dev/null 2>&1 && log_component_rule
	fi
}

# Exit status meaning "installed, but some components failed".
DOTFILES_INSTALL_PARTIAL_RC=4

# Moved to scripts/lib/installers/logging.sh, where the update's load set
# reaches it too. Kept as a name because this file's callers use it.
_install_now_seconds() { timing_now_seconds; }

print_install_timing() {
	print_timing_summary Install INSTALL_COMPONENT_SECONDS "$1"
}

# Restart-your-shell, printed when the run gave it a reason.
#
# The notice is about the operator's *current* shell being stale, and only the
# stow component changes what a login shell loads: direnv's hook and
# BROWSER=wslview live inside the stowed .bashrc rather than being appended to
# the operator's, and every other component installs a binary the existing PATH
# already finds. A run that installed docker was telling them to restart for
# nothing.
#
# Stow completes on every run, though, and the stowed files are links into the
# checkout, so whether the shell is stale is a question about content: did what
# a login shell reads change since this command started? That also catches a
# repository fast-forward that changed .bashrc without stow touching a link.
_install_shell_notice() {
	if [[ -n "${DOTFILES_SHELL_SNAPSHOT:-}" ]]; then
		[[ "$(dotfiles_shell_config_snapshot)" != "$DOTFILES_SHELL_SNAPSHOT" ]] || return 0
	else
		[[ "${INSTALL_COMPONENT_RESULT[dotfiles]:-}" == completed ]] || return 0
	fi
	echo ""
	if comp_uses_homebrew; then
		# The operator's shell may be zsh, where plain "bash" is Apple's 3.2.
		echo "  Shell configuration changed. Run: exec $(command -v bash) -l"
		echo "  New windows still start your login shell. docs/installation.md says how to start in Bash."
		return 0
	fi
	echo "  Shell configuration changed. Run: exec bash -l"
}

# What a login shell reads, by content: a link's target is what counts.
dotfiles_shell_config_snapshot() {
	local file
	for file in .bashrc .bash_aliases .inputrc .bash_profile; do
		printf '%s:%s\n' "$file" "$(cksum 2>/dev/null <"$HOME/$file" || echo missing)"
	done
}

run_install() {
	local key failures="${#COMP_REFUSED_REQUESTS[@]}" manager=apt
	if comp_uses_homebrew; then
		manager=Homebrew
	else
		apt_check_sudo_compatibility || return $?
	fi

	declare -gA INSTALL_COMPONENT_RESULT=()
	# A full update takes this before its repository step; a direct install
	# starts here.
	if [[ -z "${DOTFILES_SHELL_SNAPSHOT:-}" ]]; then
		declare -g DOTFILES_SHELL_SNAPSHOT
		DOTFILES_SHELL_SNAPSHOT="$(dotfiles_shell_config_snapshot)"
	fi

	rt_print_header 'Installing' 'Dotfiles › Install Dotfiles › Installing'
	_log_legend_line
	echo ""

	# One masked prompt here rather than sudo's silent one at whichever
	# component happens to need root first. The rest of the run uses sudo's
	# credential cache and never prompts again.
	# How long it waited is published, so a full update can show it as its own
	# section instead of folding it into whichever section is a remainder.
	local prompt_started
	prompt_started="$(_install_now_seconds)"
	# Nothing a Mac installs needs it.
	if ! comp_uses_homebrew && declare -F sudo_prime >/dev/null 2>&1; then
		sudo_prime || true
	fi
	declare -g DOTFILES_PASSWORD_WAIT_SECONDS=$(($(_install_now_seconds) - prompt_started))

	# Per-component wall-clock, so where a long install actually spends its time
	# is a measurement rather than a guess.
	#
	# Started before the preamble and after the prompt: the apt index refresh is
	# the run's own work and belongs in "Install took", which was under-reporting
	# by however long it took. How long the operator spent typing a password is
	# not the run's time and stays out of it.
	declare -gA INSTALL_COMPONENT_SECONDS=()
	local run_started started
	run_started="$(_install_now_seconds)"

	# A failed index refresh used to end the run here: no component ran, no
	# summary printed, and the operator was not even told where the log was --
	# after having typed their password. It is the likeliest failure in the
	# run (a network blip, an apt lock) and it was the only one that produced
	# no report at all, while a component that fails is recorded and the run
	# carries on. The apt-backed components cannot honestly be attempted, so
	# they are marked and skipped; the rest of the run proceeds and reports.
	local package_index_failed=false
	_run_install_preamble || package_index_failed=true
	if [[ "$package_index_failed" == true ]]; then
		log_warn "Skipping ${manager}-backed components; the rest of the run continues."
		declare -F log_component_rule >/dev/null 2>&1 && log_component_rule
	fi

	local first_component=true
	for key in "${COMP_INSTALL_ORDER[@]}"; do
		is_on "$key" || continue
		# Between components, not before the first: the heading above already
		# separates the run from what came before it.
		if [[ "$first_component" == true ]]; then
			first_component=false
		else
			declare -F log_component_rule >/dev/null 2>&1 && log_component_rule
		fi
		if [[ "$package_index_failed" == true ]] && _install_needs_package_index "$key"; then
			INSTALL_COMPONENT_RESULT["$key"]=not-run
			failures=$((failures + 1))
			log_skip "Not run, ${manager} index refresh failed: $key"
			continue
		fi
		started="$(_install_now_seconds)"
		if comp_install "$key"; then
			INSTALL_COMPONENT_RESULT["$key"]=completed
		else
			INSTALL_COMPONENT_RESULT["$key"]=failed
			failures=$((failures + 1))
			log_warn "Component install failed: $key"
		fi
		INSTALL_COMPONENT_SECONDS["$key"]=$(($(_install_now_seconds) - started))
	done

	# Nothing is running any more; the last step's animation must not outlive
	# the loop that owned it.
	declare -F _step_spinner_stop >/dev/null 2>&1 && _step_spinner_stop

	print_install_summary
	for key in ${COMP_REFUSED_REQUESTS[@]+"${COMP_REFUSED_REQUESTS[@]}"}; do
		log_warn "Not installed: $key is ${COMP_UNAVAILABLE[$key]}"
	done
	# Published as well as printed. A full update timed this phase by wrapping
	# it, which started the clock before the sudo prompt -- so the same install
	# reported "Install took 2m 04s" and "Dotfiles install 3m 17s" on one
	# screen, the difference being how long the operator took to type a
	# password. This number is the run's own work, and it is the one both say.
	declare -g DOTFILES_INSTALL_SECONDS=$(($(_install_now_seconds) - run_started))
	print_install_timing "$DOTFILES_INSTALL_SECONDS"

	_install_shell_notice
	# A distinct status for "the run completed, but N components need
	# attention". A caller sequencing further work -- bootstrap.sh -- can then
	# carry on and report, instead of treating one failed component as a reason
	# to abandon the rest of the machine setup.
	((failures == 0)) || return "$DOTFILES_INSTALL_PARTIAL_RC"
}
