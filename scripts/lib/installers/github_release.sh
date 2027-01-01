# shellcheck shell=bash

if ! declare -F github_curl >/dev/null; then
	_GITHUB_RELEASE_LIB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
	# shellcheck source=scripts/lib/github_api.sh
	source "$_GITHUB_RELEASE_LIB_DIR/github_api.sh"
fi

# shellcheck source=scripts/lib/managed_tool_state.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/managed_tool_state.sh"
if ! declare -F release_target >/dev/null 2>&1; then
	# shellcheck source=scripts/lib/arch.sh
	source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/arch.sh"
fi
# shellcheck source=scripts/lib/installers/activation.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/activation.sh"
# shellcheck source=scripts/lib/tool_resolve.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/tool_resolve.sh"

_install_lazy_from_github() {
	local binary="$1" platform="$2" ver tmp required arch_suffix tarball install_path receipt candidate digest
	install_path="$(lazy_cli_install_path "$binary")"
	receipt="$(lazy_cli_management_receipt "$binary")"
	lazy_cli_paths_are_unredirected "$binary" || {
		log_warn "$binary managed paths are redirected; refusing installation"
		return 1
	}
	if lazy_cli_command "$binary" >/dev/null 2>&1 || [[ -e "$install_path" || -L "$install_path" ]]; then
		lazy_cli_is_dotfiles_owned "$binary" || {
			log_warn "$binary exists outside verified Dotfiles ownership; preserving it"
			return 1
		}
	fi
	for required in curl tar sha256sum; do
		command -v "$required" >/dev/null 2>&1 || return 1
	done
	log_step "Install $binary from GitHub releases"
	ver="$(github_latest_release_version "jesseduffield/$binary")" || {
		echo "  Could not determine $binary version." >&2
		return 1
	}
	[[ "$ver" =~ ^[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]] || return 1
	tmp="$(mktemp -d)" || return 1
	# shellcheck disable=SC2064  # Capture this invocation's temp path now for RETURN cleanup.
	trap "rm -rf -- '$tmp'; trap - RETURN" RETURN
	arch_suffix="$(_github_arch_suffix)" || return 1
	tarball="${binary}_${ver}_${platform}_${arch_suffix}.tar.gz"
	github_curl -fsSL -o "$tmp/$tarball" \
		"https://github.com/jesseduffield/${binary}/releases/download/v${ver}/${tarball}" || return $?
	github_curl -fsSL -o "$tmp/checksums.txt" \
		"https://github.com/jesseduffield/${binary}/releases/download/v${ver}/checksums.txt" || return $?
	digest="$(awk -v file="$tarball" '$2 == file || $2 == "*" file { print $1 }' "$tmp/checksums.txt")"
	[[ "$digest" =~ ^[0-9a-fA-F]{64}$ ]] || {
		echo "  $binary checksum manifest does not identify $tarball unambiguously." >&2
		return 1
	}
	[[ "$(sha256sum "$tmp/$tarball" | cut -d' ' -f1)" == "${digest,,}" ]] || {
		echo "  $binary checksum verification failed." >&2
		return 1
	}
	tar -C "$tmp" -xzf "$tmp/$tarball" "$binary" || return $?
	[[ -f "$tmp/$binary" && ! -L "$tmp/$binary" ]] || return 1
	install -d -m 0755 "$(dirname -- "$install_path")" || return $?
	candidate="$(mktemp "$(dirname -- "$install_path")/.${binary}.candidate.XXXXXX")" || return 1
	if ! install -m 0755 "$tmp/$binary" "$candidate" || ! tool_reports_version "$ver" "$candidate" --version; then
		rm -f -- "$candidate"
		return 1
	fi
	digest="$(sha256sum "$candidate" | cut -d' ' -f1)"
	activate_managed_install "$candidate" "$install_path" "" "$receipt" "" "v${ver}|${digest}" || return $?
	rm -rf -- "$tmp"
	trap - RETURN
	log_ok "$binary v${ver} installed at $install_path"
}

# The two projects capitalise the system name differently.
install_lazygit_from_github() {
	local os
	os="$(platform_os)" || return 1
	_install_lazy_from_github lazygit "$os"
}
install_lazydocker_from_github() {
	local os
	os="$(platform_os)" || return 1
	_install_lazy_from_github lazydocker "${os^}"
}

_gh_fresh_target() {
	local path active
	for path in "$HOME/.local/bin/gh" "$HOME/.local/share/vendor-upgrades/gh.json"; do
		[[ ! -e "$path" && ! -L "$path" && "$(readlink -m -- "$path")" == "$path" ]] || return 1
	done
	active="$(command -v gh || true)"
	[[ -z "$active" || "$active" == /usr/bin/gh || "$active" == /bin/gh ]]
}

_gh_publish() (
	local state="$1" version="$2" binary="$HOME/.local/bin/gh" dir="$HOME/.local/share/vendor-upgrades"
	local arch asset digest tmp hash metadata backup previous='{}'
	[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
	umask 077
	arch="$(linux_release_arch)" || return 1
	asset="gh_${version}_linux_${arch}.tar.gz"
	digest="$(github_release_asset_sha256 cli/cli "$asset" "v$version")" || return 1
	[[ "$digest" =~ ^[0-9a-f]{64}$ ]] || return 1
	if [[ "$state" == fresh ]]; then
		_gh_fresh_target || return 1
		mkdir -p -- "${binary%/*}" "$dir" || return 1
	fi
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
	if [[ "$state" == fresh ]]; then
		_gh_fresh_target || return 1
	else
		[[ "$(_gh_local_state)" == "$state" ]] || return 1
		previous="$(<"$dir/gh.json")" || return 1
		backup="$(mktemp -d "$dir/gh-backup.XXXXXX")" || return 1
		cp -p -- "$binary" "$dir/gh.json" "$backup/" || return 1
		log_ok "GitHub CLI rollback files saved in $backup"
	fi
	metadata="$(jq -e --arg version "$version" --arg asset "$asset" --arg digest "$digest" --arg hash "${hash%% *}" '
		. + {tool:"gh",owner:"dotfiles",version:$version,asset:$asset,asset_sha256:$digest,
			binary_sha256:$hash,installed_at:(now|todate),source:("https://github.com/cli/cli/releases/tag/v"+$version)}
	' <<<"$previous")" || return 1
	activate_managed_install "$tmp/gh" "$binary" '' "$dir/gh.json" '' "$metadata" 0600
)

install_github_cli() {
	local state version installed
	if [[ "${DOTFILES_MANAGE_GH:-1}" != 1 ]]; then
		log_skip "GitHub CLI management disabled by DOTFILES_MANAGE_GH"
		return 0
	fi
	if _gh_fresh_target; then
		state=fresh
	elif state="$(_gh_local_state)"; then
		installed="${state%%|*}"
		skip_unless_forced "GitHub CLI $installed already installed" && return 0
	else
		log_warn "GitHub CLI path or receipt is unverified or shadowed. Preserving existing files."
		return 1
	fi
	version="$(github_latest_release_version cli/cli)" || return 1
	[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
	if [[ -n "${installed:-}" && "$(printf '%s\n' "$version" "$installed" | sort -V | tail -1)" != "$version" ]]; then
		log_warn "Refusing to downgrade GitHub CLI $installed to $version"
		return 1
	fi
	log_step "Install GitHub CLI $version"
	_gh_publish "$state" "$version" || {
		log_warn "GitHub CLI verification or activation failed"
		return 1
	}
	if [[ "$state" == fresh && "$(command -v gh)" != "$HOME/.local/bin/gh" ]]; then
		export PATH="$HOME/.local/bin:$PATH"
	fi
	log_ok "GitHub CLI $version installed in ~/.local/bin"
}
