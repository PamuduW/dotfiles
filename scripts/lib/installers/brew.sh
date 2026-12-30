# shellcheck shell=bash
# System packages on a Mac, from packages/packages-macos.txt.
#
# Only the packages on that list are installed or upgraded, by name. There is no
# blanket upgrade and no cleanup: the rest of the operator's Homebrew is theirs,
# and cleanup could remove the Bash this process is running in. A package the
# operator pinned stays where it is. Homebrew never needs sudo.
#
# Homebrew may still upgrade something that depends on an upgraded package. That
# check is left on, because skipping it can leave the dependent broken.
# Requires: DOTFILES_DIR, logging.sh

if ! declare -F read_packages_by_tags >/dev/null 2>&1; then
	# shellcheck source=scripts/lib/package_metadata.sh
	source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/package_metadata.sh"
fi

_brew() {
	HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_UPGRADE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 \
		HOMEBREW_NO_ENV_HINTS=1 HOMEBREW_NO_ASK=1 brew "$@" </dev/null
}

brew_refresh_index() { _brew update --quiet; }

# brew_managed_packages <installed|missing> tag...: names from the list. Fails
# when Homebrew cannot say what is installed.
brew_managed_packages() {
	local wanted="$1" name names listed state
	local -A present=()
	shift
	listed="$(PKG_FILE="${PKG_FILE:-$(package_manifest "$DOTFILES_DIR")}" read_packages_by_tags "$@")" || return 1
	names="$(_brew list --formula -1)" || return 1
	while IFS= read -r name; do
		[[ -z "$name" ]] || present["$name"]=1
	done <<<"$names"
	while IFS= read -r name; do
		[[ -n "$name" ]] || continue
		state=missing
		[[ -z "${present[$name]+x}" ]] || state=installed
		[[ "$state" != "$wanted" ]] || printf '%s\n' "$name"
	done <<<"$listed"
}

brew_install_packages() {
	local listed name
	local -a missing=() failed=()
	listed="$(brew_managed_packages missing "$@")" || {
		log_warn 'Homebrew could not list its packages; nothing was installed'
		return 1
	}
	[[ -z "$listed" ]] || mapfile -t missing <<<"$listed"
	if ((${#missing[@]} == 0)); then
		log_skip "Homebrew packages already installed: $*"
		return 0
	fi

	log_step "Install ${#missing[@]} Homebrew package(s): $*"
	if _run_quiet_command "Homebrew packages ($*)" _brew install --formula "${missing[@]}"; then
		log_ok "Homebrew packages installed: $*"
		return 0
	fi
	# One bad name or conflict fails the whole request, so ask again one at a
	# time: the rest still install, and the failures are named.
	listed="$(brew_managed_packages missing "$@")" || return 1
	missing=()
	[[ -z "$listed" ]] || mapfile -t missing <<<"$listed"
	for name in ${missing[@]+"${missing[@]}"}; do
		log_step "Install $name"
		_run_quiet_command "$name" _brew install --formula "$name" || failed+=("$name")
	done
	if ((${#failed[@]} > 0)); then
		log_warn "Homebrew packages not installed: ${failed[*]}"
		return 1
	fi
	log_ok "Homebrew packages installed: $*"
}

# The listed packages with a newer version, one per line. Reads the cached
# index; pinned packages are left out.
brew_outdated_managed() {
	local installed outdated pinned rc=0
	local -a names=()
	# shellcheck disable=SC2046  # Component package tags are an internal word list.
	installed="$(brew_managed_packages installed $(comp_package_tags system_packages) $(comp_package_tags python) $(comp_package_tags docker))" || return 1
	[[ -n "$installed" ]] || return 0
	mapfile -t names <<<"$installed"
	pinned="$(_brew list --formula --pinned)" || return 1
	# With names, `brew outdated` exits 1 to say it found some.
	outdated="$(_brew outdated --formula --quiet "${names[@]}")" || rc=$?
	((rc == 0)) || [[ -n "$outdated" ]] || return 1
	[[ -n "$outdated" ]] || return 0
	grep -Fxv -f <(printf '%s\n' "${pinned:-/}") <<<"$outdated" || true
}

check_homebrew() {
	local outdated count
	if ! outdated="$(brew_outdated_managed 2>/dev/null)"; then
		printf 'Homebrew|system packages|—|%s\n' "$UPDATE_CHECK_UNKNOWN"
		return 1
	fi
	if [[ -z "$outdated" ]]; then
		printf 'Homebrew|system packages|none (cached)|%s\n' "$UPDATE_CHECK_REFRESH_REQUIRED"
		return 1
	fi
	count="$(wc -l <<<"$outdated")"
	printf 'Homebrew|system packages|%d package(s) (cached)|%s\n' "$count" "$UPDATE_CHECK_UPGRADE"
}

upgrade_homebrew() {
	local outdated
	local -a names=()
	_run_quiet_command 'Homebrew index refresh' brew_refresh_index || return $?
	outdated="$(brew_outdated_managed)" || return $?
	if [[ -z "$outdated" ]]; then
		log_skip 'No Homebrew packages to upgrade'
		upgrade_result_set checked-no-change
		return 0
	fi
	mapfile -t names <<<"$outdated"
	log_step "Apply ${#names[@]} package upgrade(s)"
	_run_quiet_command 'Homebrew upgrade' _brew upgrade --formula "${names[@]}" || return $?
	log_ok "Upgraded ${#names[@]} package(s)"
	upgrade_result_set updated
}
