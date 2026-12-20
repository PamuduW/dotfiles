# shellcheck shell=bash

# Only the user-local override is eligible. APT owns /usr/bin/gh.
_gh_local_state() {
	local binary="$HOME/.local/bin/gh" receipt="$HOME/.local/share/vendor-upgrades/gh.json"
	local version owner hash
	[[ -f "$binary" && -x "$binary" && -O "$binary" && -f "$receipt" && -O "$receipt" &&
		"$(command -v gh)" == "$binary" && "$(readlink -f "$binary")" == "$binary" &&
		"$(readlink -f "$receipt")" == "$receipt" ]] || return 1
	version="$(jq -er 'select(.tool=="gh" and .source==("https://github.com/cli/cli/releases/tag/v"+.version)) | .version' "$receipt")" || return 1
	[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
	owner="$(jq -er '.owner' "$receipt")" || return 1
	[[ "$owner" == dotfiles || "$owner" == 'manual upstream release; not updated by Dotfiles' ]] || return 1
	hash="$(sha256sum <"$binary")" || return 1
	[[ "${hash%% *}" == "$(jq -er '.binary_sha256' "$receipt")" ]] || return 1
	tool_reports_version "$version" "$binary" --version || return 1
	printf '%s|%s\n' "$version" "$owner"
}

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

_gh_publish() (
	local state="$1" version="$2" binary="$HOME/.local/bin/gh" dir="$HOME/.local/share/vendor-upgrades"
	local arch asset digest tmp hash metadata backup
	umask 077
	arch="$(_linux_github_arch_suffix)" || return 1
	[[ "$arch" != x86_64 ]] || arch=amd64
	asset="gh_${version}_linux_${arch}.tar.gz"
	digest="$(github_release_asset_sha256 cli/cli "$asset" "v$version")" || return 1
	[[ "$digest" =~ ^[0-9a-f]{64}$ ]] || return 1
	tmp="$(mktemp -d "${binary%/*}/.gh-stage.XXXXXX")" || return 1
	trap 'rm -rf -- "$tmp"' EXIT
	github_curl -fsSL --proto '=https' --connect-timeout 10 --max-time 180 -o "$tmp/release" \
		"https://github.com/cli/cli/releases/download/v$version/$asset" || return 1
	hash="$(sha256sum <"$tmp/release")" || return 1
	[[ "${hash%% *}" == "$digest" ]] || return 1
	tar -xOzf "$tmp/release" -- "${asset%.tar.gz}/bin/gh" >"$tmp/gh" || return 1
	chmod 0755 "$tmp/gh" || return 1
	tool_reports_version "$version" "$tmp/gh" --version || return 1
	hash="$(sha256sum <"$tmp/gh")" || return 1

	# Serialize publication and recheck ownership after the download.
	exec 9<"$dir" || return 1
	flock -n 9 || return 1
	[[ "$(_gh_local_state)" == "$state" ]] || return 1
	metadata="$(jq -e --arg version "$version" --arg asset "$asset" --arg digest "$digest" --arg hash "${hash%% *}" '
		. + {owner:"dotfiles",version:$version,asset:$asset,asset_sha256:$digest,
			binary_sha256:$hash,installed_at:(now|todate),source:("https://github.com/cli/cli/releases/tag/v"+$version)}
	' "$dir/gh.json")" || return 1
	backup="$(mktemp -d "$dir/gh-backup.XXXXXX")" || return 1
	cp -p -- "$binary" "$dir/gh.json" "$backup/" || return 1
	log_ok "GitHub CLI rollback files saved in $backup"
	activate_managed_install "$tmp/gh" "$binary" '' "$dir/gh.json" '' "$metadata" 0600
)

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
