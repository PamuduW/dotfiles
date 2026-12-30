# shellcheck shell=bash
# shellcheck disable=SC2034  # Registry arrays are consumed by update_workflow.sh.
# --- repository rows ---
#
# Two repositories are reported, and both are gated before any work: the shared
# library first, because either product loads from it, then this checkout.
#
# The gate leaves the shared outcome in DOTFILES_SHARED_REPO_RESULT, declared
# beside the gate in scripts/lib/repo_update.sh, rather than threading a second
# nameref through every row-building function -- which would have grown a
# parameter per repository on four signatures and their callers.

_repo_status_row() {
	local label="$1" dir="$2" state="$3" ahead="$4" behind="$5"
	if ! command -v git >/dev/null 2>&1; then
		printf '%s|%s|—|%s\n' "$label" "$NOT_INSTALLED" "$UPDATE_CHECK_SKIP"
		return
	fi
	local branch local_rev installed available='unchecked' action="$UPDATE_CHECK_UNKNOWN"
	branch="$(git -C "$dir" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "unknown")"
	local_rev="$(git -C "$dir" rev-parse --short HEAD 2>/dev/null || echo "unknown")"
	installed="${branch}@${local_rev}"
	case "$state" in
	current)
		available='none'
		action="$UPDATE_CHECK_CURRENT"
		;;
	ahead)
		available="${ahead} local commit(s) ahead"
		action="$UPDATE_CHECK_CURRENT"
		;;
	behind)
		available="${behind} commit(s) behind"
		action="$UPDATE_CHECK_UPGRADE"
		;;
	diverged)
		available="${ahead} ahead / ${behind} behind"
		action="$UPDATE_CHECK_UNKNOWN"
		;;
	esac
	printf '%s|%s|%s|%s\n' "$label" "$installed" "$available" "$action"
	[[ "$action" == "$UPDATE_CHECK_UPGRADE" ]]
}

dotfiles_repo_status() {
	local result_name="${1:-}" state=unchecked ahead=0 behind=0
	if [[ -n "$result_name" ]]; then
		local -n repo_result_ref="$result_name"
		state="${repo_result_ref[state]:-unchecked}"
		ahead="${repo_result_ref[ahead]:-0}"
		behind="${repo_result_ref[behind]:-0}"
	fi
	_repo_status_row 'dotfiles repo' "$DOTFILES_DIR" "$state" "$ahead" "$behind"
}

shared_repo_status() {
	if [[ -z "${DOTFILES_SHARED_ROOT:-}" ]]; then
		printf 'shared repo|%s|—|%s\n' "$NOT_INSTALLED" "$UPDATE_CHECK_SKIP"
		return
	fi
	_repo_status_row 'shared repo' "$DOTFILES_SHARED_ROOT" \
		"${DOTFILES_SHARED_REPO_RESULT[state]:-unchecked}" \
		"${DOTFILES_SHARED_REPO_RESULT[ahead]:-0}" \
		"${DOTFILES_SHARED_REPO_RESULT[behind]:-0}"
}

# --- Ordered update-step registry ---
# Preview and apply both consume this registry. A step cannot appear in one
# phase without declaring the handler used by the other phase.
UPDATE_STEP_KEYS=(apt homebrew python_libs github_cli graphify boost kubeconform tflint zizmor vale yt_dlp trivy infracost terraform_mcp chrome_headless node npm markdownlint_cli2 cspell mermaid_cli playwright_cli cursor codex claude antigravity lazygit lazydocker go ubuntu_sans_mono obsidian shared repository)
declare -gA UPDATE_STEP_LABEL=(
	[github_cli]='GitHub CLI (local)' [apt]='apt packages' [homebrew]=Homebrew [python_libs]='Python libraries' [graphify]='Graphify CLI' [boost]='Boost CLI'
	[kubeconform]='Kubeconform' [tflint]='TFLint' [zizmor]='zizmor'
	[vale]='Vale' [yt_dlp]='yt-dlp' [trivy]='Trivy' [infracost]='Infracost' [terraform_mcp]='Terraform MCP server' [chrome_headless]='Chrome headless shell'
	[markdownlint_cli2]='markdownlint-cli2' [cspell]='CSpell' [mermaid_cli]='Mermaid CLI' [playwright_cli]='Playwright CLI'
	[cursor]='Cursor CLI' [codex]='Codex CLI' [claude]='Claude CLI'
	[antigravity]='Antigravity CLI'
	[lazygit]='lazygit' [lazydocker]='lazydocker'
	[node]='Node.js (nvm)' [npm]='npm' [go]='Go (asdf)'
	[ubuntu_sans_mono]='Ubuntu Sans Mono fonts' [obsidian]='Obsidian' [shared]='shared repo' [repository]='dotfiles repo'
)
declare -gA UPDATE_STEP_CHECK=(
	[github_cli]=check_github_cli [apt]=check_apt [homebrew]=check_homebrew [python_libs]=check_python_libs [graphify]=check_graphify_cli [boost]=check_boost_cli
	[kubeconform]=check_kubeconform [tflint]=check_tflint [zizmor]=check_zizmor
	[vale]=check_vale [yt_dlp]=check_yt_dlp [trivy]=check_trivy [infracost]=check_infracost [terraform_mcp]=check_terraform_mcp
	[chrome_headless]=check_chrome_headless
	[markdownlint_cli2]=check_markdownlint_cli2 [cspell]=check_cspell [mermaid_cli]=check_mermaid_cli [playwright_cli]=check_playwright_cli
	[cursor]=check_cursor_cli [codex]=check_codex_cli [claude]=check_claude_cli
	[antigravity]=check_antigravity_cli
	[lazygit]=check_lazygit [lazydocker]=check_lazydocker
	[node]=check_node [npm]=check_npm [go]=check_go [ubuntu_sans_mono]=check_ubuntu_sans_mono
	[obsidian]=check_obsidian
	[shared]=shared_repo_status
	[repository]=dotfiles_repo_status
)
declare -gA UPDATE_STEP_APPLY=(
	[github_cli]=upgrade_github_cli [apt]=_apply_apt_update_step [homebrew]=upgrade_homebrew [python_libs]=upgrade_python_libs [graphify]=upgrade_graphify_cli [boost]=upgrade_boost_cli
	[kubeconform]=upgrade_kubeconform [tflint]=upgrade_tflint [zizmor]=upgrade_zizmor
	[vale]=upgrade_vale [yt_dlp]=upgrade_yt_dlp [trivy]=upgrade_trivy [infracost]=upgrade_infracost [terraform_mcp]=upgrade_terraform_mcp
	[chrome_headless]=upgrade_chrome_headless
	[markdownlint_cli2]=upgrade_markdownlint_cli2 [cspell]=upgrade_cspell [mermaid_cli]=upgrade_mermaid_cli [playwright_cli]=upgrade_playwright_cli
	[cursor]=upgrade_cursor_cli [codex]=upgrade_codex_cli [claude]=upgrade_claude_cli
	[antigravity]=upgrade_antigravity_cli
	[lazygit]=upgrade_lazygit [lazydocker]=upgrade_lazydocker
	[node]=upgrade_node [npm]=upgrade_npm [go]=upgrade_go
	[ubuntu_sans_mono]=upgrade_ubuntu_sans_mono [obsidian]=upgrade_obsidian
	[shared]=_apply_repository_update_step [repository]=_apply_repository_update_step
)
declare -gA UPDATE_STEP_RETRY=(
	[github_cli]='dotfiles update' [apt]='sudo apt-get upgrade' [homebrew]='dotfiles update' [python_libs]='dotfiles update' [graphify]='uv tool upgrade --no-python-downloads graphifyy'
	[boost]='dotfiles update' [cursor]='dotfiles update'
	[kubeconform]='dotfiles update' [tflint]='dotfiles update' [zizmor]='dotfiles update'
	[vale]='dotfiles update' [yt_dlp]='dotfiles update' [trivy]='dotfiles update' [infracost]='dotfiles update' [terraform_mcp]='dotfiles update'
	[chrome_headless]='dotfiles update'
	[markdownlint_cli2]='dotfiles update' [cspell]='dotfiles update' [mermaid_cli]='dotfiles update' [playwright_cli]='dotfiles update'
	[codex]='dotfiles update' [claude]='claude update' [antigravity]='agy update'
	[lazygit]='dotfiles update' [lazydocker]='dotfiles update'
	[node]='nvm install --lts' [npm]='nvm install-latest-npm'
	[go]='asdf install golang latest' [ubuntu_sans_mono]='dotfiles update'
	[obsidian]='dotfiles update'
	[shared]='dotfiles update' [repository]='dotfiles update'
)

# The component each step keeps current. The two repositories have none.
declare -gA UPDATE_STEP_COMPONENT=(
	[apt]=system_packages [homebrew]=system_packages [python_libs]=python [github_cli]=github_cli [graphify]=graphify_cli [boost]=boost_cli
	[kubeconform]=kubeconform [tflint]=tflint [zizmor]=zizmor [vale]=vale [yt_dlp]=yt_dlp [trivy]=trivy
	[infracost]=infracost [terraform_mcp]=terraform_mcp [chrome_headless]=chrome_headless [node]=nodejs [npm]=nodejs
	[markdownlint_cli2]=markdownlint_cli2 [cspell]=cspell [mermaid_cli]=mermaid_cli [playwright_cli]=playwright_cli
	[cursor]=cursor_cli [codex]=codex_cli [claude]=claude_cli [antigravity]=antigravity_cli
	[lazygit]=lazygit [lazydocker]=lazydocker [go]=go [ubuntu_sans_mono]=ubuntu_sans_mono_fonts [obsidian]=obsidian
	[shared]='' [repository]=''
)

# Drop the steps this host has no component for, and the ones for a package
# manager it does not use. A step without a component entry is kept, so validation can name it.
_update_steps_for_this_host() {
	local key other=' homebrew python_libs '
	local -a kept=()
	if comp_uses_homebrew; then other=' apt '; fi
	for key in "${UPDATE_STEP_KEYS[@]}"; do
		[[ "$other" != *" $key "* ]] || continue
		[[ -z "${UPDATE_STEP_COMPONENT[$key]:-}" ]] ||
			comp_is_available "${UPDATE_STEP_COMPONENT[$key]}" || continue
		kept+=("$key")
	done
	UPDATE_STEP_KEYS=("${kept[@]}")
}
_update_steps_for_this_host

update_step_registry_validate() {
	local -A seen=()
	local key label
	for key in "${UPDATE_STEP_KEYS[@]}"; do
		[[ -n "$key" && -z "${seen[$key]+x}" ]] || return 1
		seen["$key"]=1
		[[ -n "${UPDATE_STEP_COMPONENT[$key]+x}" ]] || return 1
		label="${UPDATE_STEP_LABEL[$key]:-}"
		[[ -n "$label" && -n "${UPDATE_STEP_CHECK[$key]:-}" && -n "${UPDATE_STEP_APPLY[$key]:-}" ]] || return 1
		declare -F "${UPDATE_STEP_CHECK[$key]}" >/dev/null || return 1
		declare -F "${UPDATE_STEP_APPLY[$key]}" >/dev/null || return 1
	done
}
