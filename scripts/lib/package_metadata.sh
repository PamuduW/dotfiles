# shellcheck shell=bash
# Read package names from the tagged sections of this host's package list.

if ! declare -F platform_os >/dev/null 2>&1; then
	if [[ -z "${DOTFILES_SHARED_LIB:-}" ]]; then
		# shellcheck source=scripts/lib/shared_resolve.sh
		source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/shared_resolve.sh"
		dotfiles_shared_require "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)" || return 1
	fi
	# shellcheck source=/dev/null
	source "$DOTFILES_SHARED_LIB/platform.sh"
fi

# package_manifest <checkout>: APT names, or Homebrew names on a Mac.
package_manifest() {
	local list=packages.txt
	[[ "$(platform_os 2>/dev/null)" != darwin ]] || list=packages-macos.txt
	printf '%s/packages/%s\n' "$1" "$list"
}

read_packages_by_tags() {
	# Usage: read_packages_by_tags tag1 tag2 ...
	# Outputs package names under matching @tag sections.
	[[ -f "$PKG_FILE" ]] || {
		echo "Error: $PKG_FILE not found" >&2
		return 1
	}

	local -A wanted
	local tag
	for tag in "$@"; do wanted["$tag"]=1; done

	local current_tag="" active=0
	while IFS= read -r line || [[ -n "$line" ]]; do
		if [[ "$line" =~ ^#[[:space:]]*@([a-zA-Z_]+) ]]; then
			current_tag="${BASH_REMATCH[1]}"
			[[ -n "${wanted[$current_tag]+_}" ]] && active=1 || active=0
			continue
		fi
		[[ "$active" -eq 0 ]] && continue
		local pkg="${line%%#*}"
		pkg="${pkg#"${pkg%%[![:space:]]*}"}"
		pkg="${pkg%"${pkg##*[![:space:]]}"}"
		[[ -n "$pkg" ]] && echo "$pkg"
	done <"$PKG_FILE"
}
