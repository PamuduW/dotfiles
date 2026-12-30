#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091,SC2016,SC2034,SC2317  # Loader paths, child-shell code and test doubles.
# Which components each system gets, and that a Mac installs, reports and updates
# them without touching APT, sudo or Windows. Every Mac here is simulated.
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$TEST_DIR/.." && pwd)"
REPO_DIR="$ROOT"
# shellcheck source=tests/lib/harness.sh
source "$TEST_DIR/lib/harness.sh"
test_harness_init
PATH="$ORIGINAL_PATH"
export PATH
test_harness_report_init
# shellcheck source=tests/lib/macos.sh
source "$TEST_DIR/lib/macos.sh"
source "$ROOT/scripts/lib/components/registry.sh"

MAC_COMPONENTS='git_identity system_packages python graphify_cli boost_cli powershell go nodejs direnv docker portainer lazygit kubeconform tflint zizmor chrome_headless vale yt_dlp trivy infracost terraform_mcp markdownlint_cli2 cspell mermaid_cli playwright_cli lazydocker cursor_cli codex_cli claude_cli antigravity_cli ubuntu_sans_mono_fonts obsidian dotfiles git_credential'

# on <platform>: reload the registry as that system would.
on() {
	local answer="$1"
	platform_environment() { [[ -n "$answer" ]] && printf '%s\n' "$answer"; }
	_DOTFILES_PLATFORM_LOADED=1 source "$ROOT/scripts/lib/components/registry.sh"
}

# in_mac <code> [NAME=value...]: run code in a Mac's installer process, with the
# checkout update out of the way.
in_mac() {
	local code="$1"
	shift
	on_mac "$@" setsid --wait bash -c '
		export DOTFILES_SOURCE_ONLY=1
		set --
		source "'"$ROOT"'/scripts/install.sh"
		LOG_DIR="$HOME/log"
		dotfiles_repo_gate() { :; }
		'"$code"'
	' </dev/null 2>&1
}

# in_mac_cli <command> <code>: the same for the dotfiles command.
in_mac_cli() {
	on_mac setsid --wait bash -c '
		export DOTFILES_SOURCE_ONLY=1
		set --
		source "'"$ROOT"'/bin/bin/dotfiles"
		dotfiles_load_command "'"$1"'"
		dotfiles_repo_gate() { :; }
		'"$2"'
	' </dev/null 2>&1
}

brew_calls() { grep -c "^$1" "$MAC/state/calls" || true; }
untouched() { [[ ! -s "$FORBIDDEN" ]] || {
	cat "$FORBIDDEN" >&2; return 1
}; }
system_mac_packages() { all_mac_packages | grep -vxE 'pipx|powershell|colima|docker|docker-buildx|docker-compose'; }
all_mac_packages() { sed -n 's/^\([a-z][^ ]*\)  #.*/\1/p' "$ROOT/packages/packages-macos.txt"; }

# --- the registry ---------------------------------------------------------------

test_each_system_gets_its_components() (
	on wsl
	[[ "${#COMP_KEYS[@]}" -eq 36 && "${#COMP_UNAVAILABLE[@]}" -eq 0 ]] || return 1
	local wsl="${COMP_KEYS[*]}" order="${COMP_INSTALL_ORDER[*]}"
	on linux
	[[ "${COMP_KEYS[*]}" == "${wsl/wsl_conf /}" && "${COMP_INSTALL_ORDER[*]}" == "${order/wsl_conf /}" ]] || return 1
	on macos
	[[ "${COMP_KEYS[*]}" == "$MAC_COMPONENTS" && "${#COMP_LABELS[@]}" -eq 34 && "${#COMP_INSTALL_ORDER[@]}" -eq 34 ]] || return 1
	[[ "${COMP_LABELS[19]}" == Infracost* ]] || return 1
	[[ "${COMP_UNAVAILABLE[github_cli]}" == 'not available on macOS' ]] || return 1
	comp_registry_init
	is_on vale && ! is_on wsl_conf && ! is_on git_identity || return 1
	on ''
	[[ "${#COMP_KEYS[@]}" -eq 0 ]]
)

test_platforms_are_checked_when_declared() (
	local bad
	for bad in 'macos macos' solaris ''; do
		! comp_define fixture --label x --order 1 --platforms "$bad" 2>/dev/null || return 1
	done
	[[ " ${COMP_KEYS[*]} " != *' fixture '* ]] || return 1
	comp_define fixture --label x --order 1 || return 1
	[[ "${COMP_PLATFORMS[fixture]}" == 'wsl linux' ]]
)

test_unavailability_follows_dependencies() (
	COMP_KEYS=() COMP_LABELS=() COMP_DEPENDS_ON=() _COMP_ORDER_RANK=()
	comp_define base --label Base --order 1 --platforms wsl
	comp_define middle --label Middle --order 2 --depends base --platforms 'wsl macos'
	comp_define top --label Top --order 3 --depends middle --platforms 'wsl macos'
	comp_define alone --label Alone --order 4 --platforms 'wsl macos'
	_comp_probe_alone() { :; }
	_comp_install_alone() { :; }
	comp_registry_finalize
	comp_registry_select_platform macos
	[[ "${COMP_KEYS[*]}|${COMP_LABELS[*]}|${COMP_INSTALL_ORDER[*]}" == 'alone|Alone|alone' ]] || return 1
	[[ "${COMP_UNAVAILABLE[top]}" == *'needs middle,'* ]] && comp_registry_validate
)

test_update_steps_follow_availability() (
	export DOTFILES_SOURCE_ONLY=1
	set --
	source "$ROOT/bin/bin/dotfiles"
	dotfiles_load_command update
	local platform
	for platform in wsl linux macos; do
		on "$platform"
		source "$ROOT/scripts/lib/updates/repository.sh"
		update_step_registry_validate || return 1
		case "$platform" in
		macos) [[ "${UPDATE_STEP_KEYS[*]}" == 'homebrew python_libs graphify boost kubeconform tflint zizmor vale yt_dlp trivy infracost terraform_mcp chrome_headless node npm markdownlint_cli2 cspell mermaid_cli playwright_cli cursor codex claude antigravity lazygit lazydocker go ubuntu_sans_mono obsidian shared repository' ]] ;;
		*) [[ "${#UPDATE_STEP_KEYS[@]}" -eq 30 && " ${UPDATE_STEP_KEYS[*]} " == ' apt '* && " ${UPDATE_STEP_KEYS[*]} " != *' homebrew '* && " ${UPDATE_STEP_KEYS[*]} " != *' python_libs '* ]] ;;
		esac || return 1
	done
	unset 'UPDATE_STEP_COMPONENT[vale]'
	! update_step_registry_validate
)

# --- a Mac --------------------------------------------------------------------

test_status_never_runs_an_excluded_probe() (
	make_mac probes
	local output
	output="$(in_mac '
		for key in "${!COMP_UNAVAILABLE[@]}"; do
			eval "_comp_probe_$key() { echo \"$key\" >>\"$HOME/excluded\"; }"
		done
		py_service_send() { [[ "$1" != probe ]] || cat >"$HOME/sent"; return 1; }
		collect_component_status_rows rows
		printf "%s\n" "${rows[@]}"
		status_print_suggestions rows || true
	')" || return 1
	[[ ! -e "$MAC/home/excluded" && "$(sort "$MAC/home/sent")" == $'dotfiles\ngit_credential\ngit_identity' ]] || return 1
	[[ "$(grep -c '|' <<<"$output")" -eq 34 && "$output" == *'System packages|'*'packages not installed|missing'* ]] || return 1
	untouched
)

test_doctor_runs_from_the_command() (
	make_mac doctor
	local output
	! output="$(on_mac "$ROOT/bin/bin/dotfiles" doctor 2>&1)" || return 1
	[[ "$output" == *'Needs attention'* && "$output" != *WSL* && "$output" != *"GitHub CLI"* ]] && untouched
)

test_install_is_complete_and_repeatable() (
	make_mac install
	printf 'parallel\njq\n' >"$MAC/state/installed"
	local output
	output="$(in_mac main DOTFILES_COMPONENTS=system_packages)" || return 1
	[[ "$output" == *'macOS Dotfiles setup'* && "$output" == *'Homebrew packages installed'* ]] || return 1
	# What was there stays, and is not asked for again.
	[[ "$(sort "$MAC/state/installed")" == "$({
		echo parallel
		system_mac_packages
	} | sort)" ]] || return 1
	! grep '^install' "$MAC/state/calls" | grep -qw jq || return 1
	: >"$MAC/state/calls"
	output="$(in_mac main DOTFILES_COMPONENTS=system_packages)" || return 1
	[[ "$output" == *'already installed'* && "$(brew_calls install)" == 0 ]] && untouched
)

test_one_bad_package_does_not_stop_the_rest() (
	make_mac partial
	echo moreutils >"$MAC/state/broken"
	local output rc=0
	output="$(in_mac main DOTFILES_COMPONENTS=system_packages)" || rc=$?
	[[ "$rc" -eq 4 && "$output" == *'not installed: moreutils'* ]] || return 1
	[[ "$(sort "$MAC/state/installed")" == "$(system_mac_packages | grep -vx moreutils | sort)" ]] && untouched
)

test_offline_and_refused_homebrew_are_reported() (
	make_mac offline
	local output rc=0
	: >"$MAC/state/offline"
	output="$(in_mac 'install_release_cli() { echo "RELEASE $1"; }; main' DOTFILES_COMPONENTS=system_packages,vale)" || rc=$?
	[[ "$rc" -eq 4 && "$output" == *'Homebrew index refresh failed'* && "$output" == *'RELEASE vale'* ]] || return 1
	[[ "$(brew_calls install)" == 0 ]] || return 1
	: >"$MAC/state/refused"
	output="$(in_mac 'brew_install_packages core && exit 9; _comp_probe_system_packages')" || return 1
	[[ "$output" == *'could not list its packages'* && "$output" == *'check|package state unknown'* ]] && untouched
)

test_an_unsupported_request_is_explained_and_counted() (
	make_mac refused
	local output rc=0
	output="$(in_mac 'install_release_cli() { echo "RELEASE $1"; }; main' DOTFILES_COMPONENTS=github_cli,wsl_conf,vale)" || rc=$?
	[[ "$rc" -eq 4 && "$output" == *'github_cli was requested but is not available on macOS'* ]] || return 1
	[[ "$output" == *'Not installed: wsl_conf is not available on macOS'* && "$output" == *'RELEASE vale'* ]] && untouched
)

test_update_touches_only_listed_unpinned_packages() (
	make_mac update
	printf 'jq\nfzf\nparallel\n' | tee "$MAC/state/installed" "$MAC/state/outdated" >/dev/null
	echo fzf >"$MAC/state/pinned"
	local output
	output="$(in_mac_cli update 'check_homebrew; check_kubeconform || true; upgrade_homebrew')" || return 1
	[[ "$output" == *'Homebrew|system packages|1 package(s) (cached)|upgrade'* ]] || return 1
	[[ "$output" == *'Kubeconform|not installed|—|skip'* && "$output" == *'Upgraded 1 package(s)'* ]] || return 1
	[[ "$(<"$MAC/state/outdated")" == $'fzf\nparallel' ]] || return 1
	: >"$MAC/state/calls"
	output="$(in_mac_cli update upgrade_homebrew)" || return 1
	[[ "$output" == *'No Homebrew packages to upgrade'* && "$(brew_calls upgrade)" == 0 ]] && untouched
)

test_update_runs_end_to_end_without_apt_or_sudo() (
	make_mac update-run
	echo jq | tee "$MAC/state/installed" >"$MAC/state/outdated"
	local output
	output="$(in_mac_cli update '
		_dotfiles_run_update _dotfiles_approve true true
	')" || return 1
	[[ "$output" == *'Homebrew '*'1 package(s)'* && "$output" != *' apt'* && "$output" == *'Dry run'* ]] || return 1
	[[ "$(<"$MAC/state/outdated")" == jq && "$(brew_calls 'up[dg]')" == 0 ]] || return 1
	output="$(in_mac_cli update '
		_dotfiles_run_update _dotfiles_approve true false
	')" || return 1
	[[ "$output" == *'1 updated'*'0 failed'* && ! -s "$MAC/state/outdated" ]] && untouched
)

test_a_failed_refresh_stops_the_upgrade() (
	make_mac update-offline
	echo jq | tee "$MAC/state/installed" >"$MAC/state/outdated"
	: >"$MAC/state/offline"
	! in_mac_cli update upgrade_homebrew >/dev/null || return 1
	[[ "$(brew_calls upgrade)" == 0 && "$(<"$MAC/state/outdated")" == jq ]]
)

test_full_update_selects_only_what_a_mac_has() (
	make_mac full
	local output
	output="$(in_mac_cli full-update '
		comp_probe() { echo "installed|x"; }
		full_update_select_applied_components
		for key in "${!COMP_ON[@]}"; do ! is_on "$key" || echo "ON $key"; done | sort
	')" || return 1
	[[ "$output" == $'ON direnv\nON docker\nON dotfiles\nON git_credential\nON portainer\nON powershell\nON python\nON system_packages' ]] && untouched
)

test_restow_is_refused_from_both_places() (
	make_mac restow
	local output
	printf '#!/bin/sh\necho FreeBSD\n' >"$MAC/bin/uname"
	! output="$(on_mac "$ROOT/bin/bin/dotfiles" restow 2>&1)" || return 1
	[[ "$output" == *'links are not available on this system'* ]] || return 1
	output="$(in_mac 'ui_pause() { :; }; run_restow_flow() { echo RAN; }; _main_menu_dispatch restow || echo "RC $?"')" || return 1
	[[ "$output" == *'links are not available on this system'*'RC 1'* && "$output" != *RAN* ]] && home_is_empty && untouched
)

# ~/.local/bin is not on a Mac's PATH yet.
test_a_tool_off_path_is_not_installed_again() (
	make_mac off-path
	mkdir -p -- "$MAC/home/.local/bin"
	printf '#!/bin/sh\n' >"$MAC/home/.local/bin/lazygit"
	chmod +x "$MAC/home/.local/bin/lazygit"
	local output
	output="$(in_mac 'install_lazygit_from_github() { echo DOWNLOADED; }; _comp_install_lazygit')" || return 1
	[[ "$output" == *'lazygit already installed'* && "$output" != *DOWNLOADED* ]] && untouched
)

# The real installer on a Mac's answers: right asset, verified before it replaces
# anything.
test_release_tools_install_the_mac_build() (
	make_mac release
	local good bad output
	mkdir -p -- "$MAC/payload" "$MAC/home/.local/bin" "$MAC/home/.local/share/dotfiles"
	printf '#!/bin/sh\necho "kubeconform v2.0.0"\n' >"$MAC/payload/kubeconform"
	chmod +x "$MAC/payload/kubeconform"
	tar -czf "$MAC/good.tgz" -C "$MAC/payload" kubeconform
	# Another system's program: it cannot run here.
	printf '\317\372\355\376not for this system' >"$MAC/payload/kubeconform"
	tar -czf "$MAC/bad.tgz" -C "$MAC/payload" kubeconform
	good="$(sha256sum "$MAC/good.tgz" | cut -d' ' -f1)"
	bad="$(sha256sum "$MAC/bad.tgz" | cut -d' ' -f1)"
	local code='
		github_api_release_json() { printf "{\"tag_name\":\"v2.0.0\",\"assets\":[{\"name\":\"%s\",\"digest\":\"sha256:%s\"}]}" "$ASSET" "$DIGEST"; }
		github_curl() { echo "${*: -1}" >>"$HOME/urls"; cp -- "$ARCHIVE" "$3"; }
		install_release_cli kubeconform && echo INSTALLED || echo REFUSED
	'
	output="$(in_mac "$code" ASSET=kubeconform-linux-arm64.tar.gz DIGEST="$good" ARCHIVE="$MAC/good.tgz")" || return 1
	[[ "$output" == *REFUSED* && ! -e "$MAC/home/urls" ]] || return 1
	output="$(in_mac "$code" ASSET=kubeconform-darwin-arm64.tar.gz DIGEST="$bad" ARCHIVE="$MAC/good.tgz")" || return 1
	[[ "$output" == *'verification failed'*REFUSED* ]] || return 1
	output="$(in_mac "$code" ASSET=kubeconform-darwin-arm64.tar.gz DIGEST="$good" ARCHIVE="$MAC/good.tgz")" || return 1
	[[ "$output" == *INSTALLED* && "$(tail -n1 "$MAC/home/urls")" == */v2.0.0/kubeconform-darwin-arm64.tar.gz ]] || return 1
	echo v1.0.0 >"$MAC/home/.local/share/dotfiles/kubeconform.version"
	output="$(in_mac "$code" DOTFILES_FORCE_REINSTALL=1 ASSET=kubeconform-darwin-arm64.tar.gz DIGEST="$bad" ARCHIVE="$MAC/bad.tgz")" || return 1
	[[ "$output" == *'did not report v2.0.0'*REFUSED* ]] || return 1
	[[ "$("$MAC/home/.local/bin/kubeconform")" == 'kubeconform v2.0.0' ]] || return 1
	[[ "$(ls -A "$MAC/home/.local/bin")" == kubeconform ]] && untouched
)

test_the_mac_package_list_is_usable() (
	source "$TEST_DIR/lib/dotfiles_env.sh"
	source "$ROOT/scripts/menus/package_lib.sh"
	package_metadata_load "$ROOT/packages/packages-macos.txt" || return 1
	[[ "${#PACKAGE_LIB_NAMES[@]}" -eq "$(all_mac_packages | wc -l)" ]] || return 1
	local name
	for name in build-essential bubblewrap strace wslu xdg-utils fd-find python3; do
		[[ " ${PACKAGE_LIB_NAMES[*]} " != *" $name "* ]] || return 1
	done
	# Everything the session needs to start, except the Python it only checks for.
	for name in bash coreutils flock git grep; do
		[[ " ${PACKAGE_LIB_NAMES[*]} " == *" $name "* ]] || return 1
	done
	make_mac packages
	[[ "$(on_mac "$ROOT/bin/bin/dotfiles" packages 2>&1)" != *docker-ce* ]]
)

check 'WSL, Linux and macOS each get their own components' test_each_system_gets_its_components
check 'an unknown, repeated or empty platform is refused' test_platforms_are_checked_when_declared
check 'a component is unavailable when its dependency is' test_unavailability_follows_dependencies
check 'update steps match the available components' test_update_steps_follow_availability
check 'a Mac status never runs an excluded probe' test_status_never_runs_an_excluded_probe
check 'dotfiles doctor runs on a Mac' test_doctor_runs_from_the_command
check 'a Mac install is complete, keeps other packages and repeats cleanly' test_install_is_complete_and_repeatable
check 'one bad Homebrew package does not stop the rest' test_one_bad_package_does_not_stop_the_rest
check 'an offline or refused Homebrew is reported' test_offline_and_refused_homebrew_are_reported
check 'an unsupported request is explained and counted' test_an_unsupported_request_is_explained_and_counted
check 'an update touches only listed, unpinned packages' test_update_touches_only_listed_unpinned_packages
check 'a Mac update and dry run need no APT or sudo' test_update_runs_end_to_end_without_apt_or_sudo
check 'a failed index refresh stops the upgrade' test_a_failed_refresh_stops_the_upgrade
check 'full update selects only what a Mac has' test_full_update_selects_only_what_a_mac_has
check 'restow is refused on an unknown system from the command and the menu' test_restow_is_refused_from_both_places
check 'a tool that is not on PATH is not installed again' test_a_tool_off_path_is_not_installed_again
check 'release tools install the verified Mac build and keep the old one' test_release_tools_install_the_mac_build
check 'the Mac package list loads and has no Linux names' test_the_mac_package_list_is_usable

finish_tests
