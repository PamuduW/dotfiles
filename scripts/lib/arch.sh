# shellcheck shell=bash
# The processor names upstream projects use in their Linux release assets.
# Detection itself is shared; the naming is this product's business.

if [[ -z "${DOTFILES_SHARED_LIB:-}" ]]; then
	# shellcheck source=scripts/lib/shared_resolve.sh
	source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/shared_resolve.sh"
	dotfiles_shared_require "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)" || return 1
fi
# shellcheck source=/dev/null
source "$DOTFILES_SHARED_LIB/platform.sh"

# amd64 or arm64 on Linux. Any other host fails, so an installer that knows only
# Linux assets cannot hand it one. Silent: callers name the tool in their error.
linux_release_arch() {
	[[ "$(platform_os 2>/dev/null)" == linux ]] || return 1
	platform_arch 2>/dev/null
}

# x86_64 or arm64, the spelling lazygit and lazydocker publish under.
_linux_github_arch_suffix() {
	local arch
	arch="$(platform_arch)" || return 1
	[[ "$arch" != amd64 ]] || arch=x86_64
	printf '%s\n' "$arch"
}
