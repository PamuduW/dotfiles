# shellcheck shell=bash
# Whether this host has any Dotfiles components to probe, install or link.
#
# The registry holds APT packages, Linux binaries and WSL settings. Until a
# component declares what it means on a Mac, the actions that walk the registry
# or link the stowed files stop here instead of guessing.

# shellcheck source=/dev/null
source "$DOTFILES_SHARED_LIB/platform.sh"

components_supported_here() {
	[[ "$(platform_os 2>/dev/null)" == darwin ]] || return 0
	printf '  Dotfiles components are not available on macOS yet. Nothing was changed.\n' >&2
	return 1
}
