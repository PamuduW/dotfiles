# shellcheck shell=bash
# Shared CLI discovery and version reading.
#
# Status probes (components/probes.sh) and update checks (updates/*.sh) both
# need to answer "where is this tool, and what version is it?" for the same
# set of CLIs. This module owns that so the two paths cannot disagree.

if [[ "${_DOTFILES_TOOL_RESOLVE_LOADED:-0}" == 1 ]]; then
	return 0
fi
_DOTFILES_TOOL_RESOLVE_LOADED=1

# Print the path of the first usable executable: every candidate on PATH first,
# then the vendor-local ~/.local/bin fallback several installers use.
# NAMES is a space-separated candidate list in preference order.
# Whether a resolved path is a Windows executable reached through WSL interop.
#
# `appendWindowsPath` puts the Windows PATH on ours, so `command -v cursor`
# happily returns "/mnt/c/Program Files/cursor/...". That is the Windows editor,
# not the Linux CLI: the installer skipped as though the CLI were present, and
# the probe then invoked a Windows binary through interop and timed out.
tool_path_is_windows_interop() {
	local path="$1"
	[[ "$path" == "${DOTFILES_WINDOWS_MOUNT_ROOT:-/mnt}"/* || "$path" == *.exe ]]
}

tool_resolve() {
	local names="$1" name resolved
	for name in $names; do
		if resolved="$(command -v "$name" 2>/dev/null)"; then
			tool_path_is_windows_interop "$resolved" && continue
			printf '%s\n' "$resolved"
			return 0
		fi
	done
	for name in $names; do
		if [[ -x "$HOME/.local/bin/$name" ]]; then
			printf '%s\n' "$HOME/.local/bin/$name"
			return 0
		fi
	done
	return 1
}

# Cursor's CLI can move a machine to Grok Build, which then owns `agent`. Cursor
# leaves a record of it; Grok's own installer leaves only the link.
cursor_cli_is_grok() {
	local binary config="${CURSOR_CONFIG_DIR:-}"
	[[ -n "$config" ]] || config="${XDG_CONFIG_HOME:+$XDG_CONFIG_HOME/cursor}"
	[[ ! -e "${config:-$HOME/.cursor}/grok-switch.json" ]] || return 0
	binary="$(tool_resolve 'agent cursor-agent')" || return 1
	binary="$(readlink -f -- "$binary" 2>/dev/null)" || return 1
	[[ "${binary##*/}" == agent-host* ]]
}

# Print a tool's raw version output, or return 1 when it cannot be read.
#
# This deliberately does not pipe into head: `cmd --version | head -n1` reports
# the exit status of head, which is 0 even when cmd failed and produced nothing,
# so a trailing `|| echo installed` fallback could never fire and the caller
# printed an empty version instead. Callers do their own first-line or regex
# extraction on the returned text.
tool_version_raw() {
	local binary="$1" raw
	shift
	raw="$("$binary" "$@" 2>/dev/null)" || return 1
	[[ -n "$raw" ]] || return 1
	printf '%s' "$raw"
}

# Require a successful probe and a complete version token on its first line.
tool_reports_version() {
	local expected="${1#v}" raw
	shift
	raw="$(tool_version_raw "$@")" || return 1
	raw="${raw%%$'\n'*}"
	[[ "$raw" =~ (^|[^[:alnum:]_.+-])v?"$expected"([^[:alnum:]_.+-]|$) ]]
}
