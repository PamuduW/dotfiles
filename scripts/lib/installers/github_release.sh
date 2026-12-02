# shellcheck shell=bash

if ! declare -F github_curl >/dev/null; then
	_GITHUB_RELEASE_LIB_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
	# shellcheck source=scripts/lib/github_api.sh
	source "$_GITHUB_RELEASE_LIB_DIR/github_api.sh"
fi

# shellcheck source=scripts/lib/managed_tool_state.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/managed_tool_state.sh"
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
	arch_suffix="$(_linux_github_arch_suffix)" || return 1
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

install_lazygit_from_github() { _install_lazy_from_github lazygit linux; }
install_lazydocker_from_github() { _install_lazy_from_github lazydocker Linux; }
