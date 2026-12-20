# shellcheck shell=bash

check_github_cli() {
	local state version owner latest
	if [[ ! -e "$HOME/.local/bin/gh" && ! -L "$HOME/.local/bin/gh" ]]; then
		printf 'GitHub CLI (local)|%s|—|skip\n' "$NOT_INSTALLED"
		return 1
	fi
	state="$(_gh_local_state)" || {
		printf 'GitHub CLI (local)|unverified|—|external\n'
		return 1
	}
	IFS='|' read -r version owner <<<"$state"
	if [[ "${DOTFILES_MANAGE_GH:-1}" != 1 ]]; then
		printf 'GitHub CLI (local)|%s|—|external\n' "$version"
		return 1
	fi
	latest="$(_github_latest_version cli/cli)" || latest=—
	if [[ "$owner" != dotfiles && "$latest" == "$version" ]]; then
		printf 'GitHub CLI (local)|%s|%s|refresh-required\n' "$version" "$latest"
		return 1
	fi
	_version_check_row 'GitHub CLI (local)' "$version" "$latest"
}

upgrade_github_cli() {
	local state version owner latest receipt="$HOME/.local/share/vendor-upgrades/gh.json"
	if ! state="$(_gh_local_state)"; then
		if [[ "${DOTFILES_MANAGE_GH:-}" == 1 ]] ||
			{ [[ "${DOTFILES_MANAGE_GH:-}" != 0 && -f "$receipt" && ! -L "$receipt" ]] &&
				jq -e '.owner=="dotfiles"' "$receipt" >/dev/null 2>&1; }; then
			log_warn 'GitHub CLI requires an active, verified user-local binary and vendor receipt.'
			return 1
		fi
		log_skip 'No verified user-local GitHub CLI to manage'
		upgrade_result_set skipped
		return 0
	fi
	IFS='|' read -r version owner <<<"$state"
	if [[ "${DOTFILES_MANAGE_GH:-1}" != 1 ]]; then
		log_skip 'GitHub CLI updates disabled by DOTFILES_MANAGE_GH'
		upgrade_result_set skipped
		return 0
	fi
	latest="$(_github_latest_version cli/cli)" || return 1
	[[ "$latest" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
	if _version_gt "$version" "$latest" || [[ "$version" == "$latest" && "$owner" == dotfiles ]]; then
		log_skip "GitHub CLI already current ($version)"
		upgrade_result_set already-current
		return 0
	fi
	_gh_publish "$state" "$latest" || {
		log_warn 'GitHub CLI verification or activation failed. Check the binary and receipt before retrying.'
		return 1
	}
	log_ok "GitHub CLI $latest managed in ~/.local/bin"
	upgrade_result_set updated
}
