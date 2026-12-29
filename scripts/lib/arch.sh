# shellcheck shell=bash
# The system and processor names upstream projects use in their release assets.
# Detection itself is shared; the naming is this product's business.

if [[ -z "${DOTFILES_SHARED_LIB:-}" ]]; then
	# shellcheck source=scripts/lib/shared_resolve.sh
	source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/shared_resolve.sh"
	dotfiles_shared_require "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)" || return 1
fi
# shellcheck source=/dev/null
source "$DOTFILES_SHARED_LIB/platform.sh"

# "linux amd64", "linux arm64" or "darwin arm64". Anything else fails, an Intel
# Mac included. Silent, like the rest of this file: callers name the tool in
# their error.
release_target() {
	local os arch
	os="$(platform_os 2>/dev/null)" && arch="$(platform_arch 2>/dev/null)" || return 1
	[[ "$os $arch" != 'darwin amd64' ]] || return 1
	printf '%s %s\n' "$os" "$arch"
}

# amd64 or arm64 on Linux only, for the installers that know no other assets.
linux_release_arch() {
	[[ "$(platform_os 2>/dev/null)" == linux ]] || return 1
	platform_arch 2>/dev/null
}

# x86_64 or arm64, the spelling lazygit and lazydocker publish under.
_github_arch_suffix() {
	local target
	target="$(release_target)" || return 1
	target="${target#* }"
	[[ "$target" != amd64 ]] || target=x86_64
	printf '%s\n' "$target"
}
