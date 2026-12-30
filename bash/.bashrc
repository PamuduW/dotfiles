# shellcheck shell=bash
# shellcheck disable=SC1090,SC1091

# Boost's feature-flag refresh sends the Git email and the repository name to
# JFrog whenever its cache expires, from any agent hook. Agentbot pins every
# flag locally, so the remote values change nothing; turn the fetch off. Above
# the interactive guard, so an editor's non-interactive WSL server gets it too.
export BOOST_FEATURE_FLAGS_DISABLE=1

# The Archify skill's browser gate drives the Chrome headless shell Dotfiles
# installs, and its finalize step otherwise checks GitHub for a newer Archify on
# every render. Above the guard for the same reason as Boost's flag.
export ARCHIFY_UPDATE_CHECK_DISABLED=1
if [ -x "$HOME/.local/bin/chrome-headless-shell" ]; then
	export ARCHIFY_CHROME="$HOME/.local/bin/chrome-headless-shell"
fi

# The verify-citations skill stops without a contact email; Crossref, DBLP,
# Semantic Scholar, arXiv and DataCite receive it in each request's User-Agent.
# The operator chose this address on 2026-10-14, knowing this file is public.
export CONTACT_EMAIL=pamuduwijesingha2k20@gmail.com

# Trivy: no telemetry and no version check on any run.
export TRIVY_DISABLE_TELEMETRY=true
export TRIVY_SKIP_VERSION_CHECK=true
# Infracost: plugins change only when they are refreshed, not on every scan.
# Every run otherwise starts `claude plugin list` to look for Infracost's own
# agent plugin, which touches Claude Code's state; a path that does not exist
# stops that (2.17.0; `/bin/false` does not, it falls back to `claude`).
export INFRACOST_CLI_PLUGIN_AUTO_UPDATE=false
export INFRACOST_CLI_CLAUDE_PATH=/nonexistent/claude

# Put a directory first on PATH, once, however often this file is read.
__dotfiles_path_first() {
	local path=":$PATH:"
	while [[ "$path" == *":$1:"* ]]; do path=${path/":$1:"/:}; done
	path="$1$path"
	export PATH="${path%:}"
}

# macOS starts every shell without Homebrew. Above the guard, so a login shell
# that an agent or editor starts without a terminal finds the tools too.
if [[ "$OSTYPE" == darwin* ]]; then
	export HOMEBREW_PREFIX="${HOMEBREW_PREFIX:-/opt/homebrew}"
	_dotfiles_node=''
	case "$-" in
	*i*) ;;
	*)
		# nvm loads only below the guard. Keep the Node version the caller chose,
		# or use the default that Dotfiles pins.
		_dotfiles_node="$HOME/.nvm/versions/node/"
		case ":$PATH:" in
		*":$_dotfiles_node"*)
			_dotfiles_dir=":$PATH:"
			_dotfiles_dir="${_dotfiles_dir#*":$_dotfiles_node"}"
			_dotfiles_node="$_dotfiles_node${_dotfiles_dir%%:*}"
			;;
		*)
			_dotfiles_dir=''
			[ -r "$HOME/.nvm/alias/default" ] && IFS= read -r _dotfiles_dir <"$HOME/.nvm/alias/default"
			_dotfiles_node="$_dotfiles_node$_dotfiles_dir/bin"
			;;
		esac
		;;
	esac
	for _dotfiles_dir in "$HOMEBREW_PREFIX/sbin" "$HOMEBREW_PREFIX/bin" "$_dotfiles_node" "$HOME/bin" "$HOME/.local/bin" \
		"$HOME/.asdf/shims" "$HOME/.asdf/bin"; do
		[ -d "$_dotfiles_dir" ] && __dotfiles_path_first "$_dotfiles_dir"
	done
	unset _dotfiles_dir _dotfiles_node
fi

# If not running interactively, don't do anything (avoid breaking scripts)
case "$-" in
*i*) ;;
*) return ;;
esac

# The rest needs a newer Bash than the 3.2 in /bin on a Mac.
if ((BASH_VERSINFO[0] < 5)); then
	printf 'The Dotfiles shell setup needs Bash 5. Run: exec %s/bin/bash -l\n' "${HOMEBREW_PREFIX:-/usr}" >&2
	return
fi

# Ensure ~/bin is on PATH (for stowed commands like ~/bin/ex)
[ -d "$HOME/bin" ] && __dotfiles_path_first "$HOME/bin"

# Ensure ~/.local/bin is on PATH (for Cursor Agent and other user installs)
[ -d "$HOME/.local/bin" ] && __dotfiles_path_first "$HOME/.local/bin"

# Use Windows browser opener from WSL-aware tools when available
if command -v wslview >/dev/null 2>&1; then
	export BROWSER=wslview
fi

# Optional: bash-completion (if available)
if [ -r /etc/bash_completion ]; then
	. /etc/bash_completion
elif [ -r "${HOMEBREW_PREFIX:-}/etc/profile.d/bash_completion.sh" ]; then
	. "${HOMEBREW_PREFIX:-}/etc/profile.d/bash_completion.sh"
fi

# Initialize zoxide (smart directory jumping) if installed
if command -v zoxide >/dev/null 2>&1; then
	eval "$(zoxide init bash)"
fi

# Initialize fzf keybindings (Ctrl+R history, Ctrl+T file, Alt+C cd)
eval "$(fzf --bash 2>/dev/null)" || true

# Initialize direnv (directory-based environment loader) if installed
if command -v direnv >/dev/null 2>&1; then
	eval "$(direnv hook bash)"
fi

# --- History ---
HISTSIZE=10000
HISTFILESIZE=20000
HISTCONTROL=ignoreboth:erasedups
shopt -s histappend

# --- dotfiles prompt (time + blank line + git symbols + exit code) ---

# Bright colors (PS1-safe when wrapped in \[ \])
c_reset="\[\e[0m\]"
c_time="\[\e[90m\]" # gray
c_user="\[\e[32m\]" # green
c_path="\[\e[34m\]" # blue
c_git="\[\e[33m\]"  # yellow
c_err="\[\e[31m\]"  # red

__dotfiles_git() {
	# Porcelain quotes newlines in paths. Only read the headers and XY fields.
	GIT_OPTIONAL_LOCKS=0 git status --porcelain=v2 --branch --no-ahead-behind --untracked-files=normal 2>/dev/null |
		LC_ALL=C awk '
			/^# branch[.]oid / { oid = substr($3, 1, 7) }
			/^# branch[.]head / { branch = $3 }
			/^[12u] / {
				if (substr($2, 1, 1) != ".") staged = "✚"
				if (substr($2, 2, 1) != ".") dirty = "✱"
			}
			/^[?] / { untracked = "?" }
			END {
				if (branch == "") exit
				if (branch == "(detached)") branch = oid
				symbols = staged dirty untracked
				printf "(%s%s%s)", branch, (symbols ? " " : ""), symbols
			}'
}

cloud-prompt() {
	local snapshot context namespace
	case ${1:-on} in
	off)
		unset __dotfiles_kube_snapshot
		return 0
		;;
	on | refresh) ;;
	*)
		printf 'Usage: cloud-prompt [on|refresh|off]\n' >&2
		return 2
		;;
	esac

	__dotfiles_kube_snapshot='?'
	if snapshot=$(timeout 2 kubectl config view --minify -o 'jsonpath={.current-context}{"\t"}{.contexts[0].context.namespace}' 2>/dev/null) &&
		[[ "$snapshot" == ?*$'\t'* ]]; then
		context=${snapshot%%$'\t'*}
		namespace=${snapshot#*$'\t'}
		__dotfiles_kube_snapshot="$context/${namespace:-default}"
	fi
}

__dotfiles_cloud() {
	local LC_ALL=C key value hints="" warning="" color=$c_git
	local prod='(^|[^a-z0-9])(prod|production|prd)([^a-z0-9]|$)'
	for key in aws-profile az-label k8s-snapshot; do
		case $key in
		aws-profile) value=${AWS_PROFILE:-${AWS_DEFAULT_PROFILE:-}} ;;
		az-label) value=${DOTFILES_AZURE_LABEL:-} ;;
		k8s-snapshot) value=$__dotfiles_kube_snapshot ;;
		esac
		[[ -n "$value" ]] || continue
		if [[ ${value,,} =~ $prod ]]; then
			warning=" !PROD"
			color=$c_err
		fi
		[[ $value =~ ^[a-zA-Z0-9@._:/+-]{1,96}$ ]] || value='?'
		hints+=" $key=$value"
	done
	cloud_part=" ${color}[unverified${warning}${hints}]${c_reset}"
}

__dotfiles_prompt() {
	local exit_code=$? # MUST be first line
	local git_part="" cloud_part="" err_part

	# Expand branch text as data after Bash has parsed PS1 substitutions.
	__dotfiles_git_text="$(
		set -o pipefail
		__dotfiles_git
	)" || __dotfiles_git_text=""
	if [[ -n "$__dotfiles_git_text" ]]; then
		if shopt -q promptvars; then
			git_part=" \${__dotfiles_git_text}"
		else
			git_part=" $__dotfiles_git_text"
		fi
		git_part="${c_git}${git_part}${c_reset}"
	fi

	if [ "$exit_code" -ne 0 ]; then
		err_part=" ${c_err}✗${exit_code}${c_reset}"
	else
		err_part=""
	fi

	if [[ -n ${__dotfiles_kube_snapshot:-} ]]; then
		__dotfiles_cloud
	fi
	PS1="\n${c_time}\t ${c_user}\u@\h${c_reset} ${c_path}\w${c_reset}${git_part}${cloud_part}${err_part}\n\$ "
}

__dotfiles_prompt_command() {
	__dotfiles_prompt
	history -a
	history -n
}

codex-safe() {
	codex -C "$PWD" -s workspace-write -a on-request "$@"
}

codex-host() {
	codex -C "$PWD" --approve-for-me "$@"
}

# Preserve any existing PROMPT_COMMAND; keep ours first so $? is correct.
if declare -p PROMPT_COMMAND 2>/dev/null | grep -q 'declare \-a'; then
	_dotfiles_prompt_registered=false
	for _dotfiles_prompt_entry in "${PROMPT_COMMAND[@]}"; do
		[[ "$_dotfiles_prompt_entry" == __dotfiles_prompt_command ]] && _dotfiles_prompt_registered=true
	done
	if [[ "$_dotfiles_prompt_registered" == false ]]; then
		PROMPT_COMMAND=(__dotfiles_prompt_command "${PROMPT_COMMAND[@]}")
	fi
elif [ -n "${PROMPT_COMMAND:-}" ]; then
	case ";${PROMPT_COMMAND// /};" in
	*';__dotfiles_prompt_command;'*) ;;
	*) PROMPT_COMMAND="__dotfiles_prompt_command; ${PROMPT_COMMAND}" ;;
	esac
else
	PROMPT_COMMAND="__dotfiles_prompt_command"
fi
unset _dotfiles_prompt_registered _dotfiles_prompt_entry

# --- nvm (Node Version Manager) ---
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
[ -s "$NVM_DIR/bash_completion" ] && . "$NVM_DIR/bash_completion"

# --- asdf (version manager) ---
__dotfiles_path_first "$HOME/.asdf/shims"
__dotfiles_path_first "$HOME/.asdf/bin"

# --- Agentbot MCP credentials ---
# Agentbot resolves the saved GitLab token per call. Preserve explicit overrides.
#
# The managed MCP entries reference their credential by environment variable
# name, never by value: Claude and Cursor render `${GITHUB_MCP_TOKEN}` into a
# header and Codex names it in `bearer_token_env_var`. A client launched from
# this shell inherits the variable; nothing on disk carries the secret into a
# configuration file.
#
# The token itself lives in a mode-0600 file under ~/.config/agentbot, written
# by Token Config. Read here only when the file is safe: a regular file, not a
# symlink, mode 600, in a mode-700 directory. Anything else is left unset, and
# `agentbot mcp status` reports the reference as missing rather than a shell
# silently exporting whatever a tampered file contained.
__dotfiles_export_agentbot_token() {
	local file="$1" key="$2" name="$3" line mode
	[ -f "$file" ] && [ ! -L "$file" ] || return 0
	# Apple's stat has no -c, and its answer starts with the special bits.
	mode="$(stat -c %a -- "$file" 2>/dev/null || stat -f %Mp%Lp -- "$file" 2>/dev/null)"
	[ "${mode#0}" = 600 ] || return 0
	mode="$(stat -c %a -- "${file%/*}" 2>/dev/null || stat -f %Mp%Lp -- "${file%/*}" 2>/dev/null)"
	[ "${mode#0}" = 700 ] || return 0
	IFS= read -r line <"$file" || return 0
	case "$line" in
	"$key"=?*) export "$name=${line#"$key"=}" ;;
	esac
}

__dotfiles_agentbot_config="${XDG_CONFIG_HOME:-$HOME/.config}/agentbot"
# GitHub stores one token under its own name and it serves both the skill
# installs and the MCP entry, so the value is exported under the name the
# catalog references rather than duplicated on disk.
__dotfiles_export_agentbot_token \
	"$__dotfiles_agentbot_config/github.env" GITHUB_TOKEN GITHUB_MCP_TOKEN
unset __dotfiles_agentbot_config
unset -f __dotfiles_export_agentbot_token

if [ -f ~/.bash_aliases ]; then
	. ~/.bash_aliases
fi

# Node trusts an extra CA bundle only on machines that have one.
if [ -f "$HOME/node-extra-ca-certs-bundle.pem" ]; then
	export NODE_EXTRA_CA_CERTS="$HOME/node-extra-ca-certs-bundle.pem"
fi
