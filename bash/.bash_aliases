# shellcheck shell=bash

# ------------------------------------
# Navigation helpers
# ------------------------------------
alias ..='cd ..'         # go up one directory
alias ...='cd ../..'     # go up two levels
alias ....='cd ../../..' # go up three levels
alias c='clear'          # clear the terminal screen
alias h='history'        # show shell history

# ------------------------------------
# Improved listing and stats (eza)
# ------------------------------------
if command -v eza >/dev/null 2>&1; then
	alias ls='eza --color=auto'
	alias ll='eza -alF --git'
	alias la='eza -a'
	alias l='eza -F'
	alias tree1='eza --tree --level=1'
	alias tree2='eza --tree --level=2'
else
	alias ls='ls --color=auto'
	alias ll='ls -alF'
	alias la='ls -A'
	alias l='ls -CF'
	alias tree1='tree -L 1'
	alias tree2='tree -L 2'
fi
alias dfh='df -h'
alias duh='du -sh *'

# ------------------------------------
# Quick system info
# ------------------------------------
if [[ "$OSTYPE" == darwin* ]]; then
	alias ports='lsof -nP -iTCP -sTCP:LISTEN' # show listening TCP ports
	alias mem='memory_pressure -Q'            # free memory percentage
	alias ipinfo='ifconfig'                   # IP configuration
else
	alias ports='ss -tulpen' # show listening/tcp/udp with details
	alias mem='free -h'      # memory usage human-readable
	alias ipinfo='ip a'      # IP configuration
	alias aptup='sudo apt update && sudo apt upgrade -y'
	alias aptclean='sudo apt autoremove -y && sudo apt autoclean'
	# Remove Windows metadata stream sidecar files.
	alias cleanzone='find . -type f \( -name "*Zone.Identifier*" -o -name "*:Zone.Identifier*" -o -name "*sec.endpointdlp*" -o -name "*:sec.endpointdlp*" \) -print -delete'
fi
alias cpu='top'               # CPU usage (interactive)
alias myip='curl ifconfig.me' # external IP

# ------------------------------------
# Search utilities
# ------------------------------------
alias grep='grep --color=auto'   # colorize grep output
alias egrep='egrep --color=auto' # colorize egrep output
alias fgrep='fgrep --color=auto' # colorize fgrep output

# ------------------------------------
# Git shortcuts
# ------------------------------------
alias gitlog='git log --oneline --graph --decorate --all' # short visual log

# ------------------------------------
# Docker shortcuts
# ------------------------------------
if [[ -z "${DOTFILES_DIR:-}" ]]; then
	_dotfiles_aliases="${BASH_SOURCE[0]}"
	if [[ -L "$_dotfiles_aliases" ]]; then
		_dotfiles_aliases="$(readlink -f "$_dotfiles_aliases")"
	fi
	DOTFILES_DIR="$(cd "$(dirname "$_dotfiles_aliases")/.." && pwd)"
fi
# shellcheck source=scripts/lib/docker.sh
if [[ -f "$DOTFILES_DIR/scripts/lib/docker.sh" ]]; then
	# shellcheck disable=SC1091
	source "$DOTFILES_DIR/scripts/lib/docker.sh"
fi

dpot() {
	if (($# > 1)); then
		printf 'Usage: dpot [start|stop]\n' >&2
		return 2
	fi
	case "${1-start}" in
	start) ;;
	stop)
		dpotstop
		return $?
		;;
	*)
		printf 'Usage: dpot [start|stop]\n' >&2
		return 2
		;;
	esac
	run_docker start portainer || {
		local rc=$?
		! _docker_on_mac || docker version >/dev/null 2>&1 ||
			printf 'Docker is not running. To start it: %s\n' "$(docker_mac_start_hint)" >&2
		return "$rc"
	}
	local started_at logs token attempt
	if started_at="$(run_docker inspect --format '{{.State.StartedAt}}' portainer 2>/dev/null)" && [[ -n "$started_at" ]]; then
		for ((attempt = 0; attempt < 10; attempt++)); do
			# Docker sends container stderr logs to stderr too; run_docker hides it.
			if ! logs="$(docker logs --since "$started_at" --tail 200 portainer 2>&1)"; then
				! _docker_on_mac || break
				logs="$(sudo docker logs --since "$started_at" --tail 200 portainer 2>&1)" || break
			fi
			token="$(sed -nE 's/^[[:space:]]*setup_token=([^[:space:]]+)[[:space:]]*$/\1/p' <<<"$logs" | tail -n 1)"
			if [[ -n "$token" ]]; then
				printf 'Setup token: %s\n' "$token"
				echo 'Portainer started at https://localhost:9443'
				return 0
			fi
			if [[ "$logs" == *'starting HTTPS server'* ]]; then
				echo 'Portainer started at https://localhost:9443'
				return 0
			fi
			sleep 0.5
		done
	fi
	echo 'If first-time setup asks for a token, check: docker logs portainer'
	echo 'Portainer started at https://localhost:9443'
}
dpotstop() {
	run_docker stop portainer && echo 'Portainer stopped'
}
dclean() {
	echo "This will remove ALL unused Docker data (images, containers, networks) AND volumes."
	read -r -p "Are you sure? [y/N] " _reply
	case "$_reply" in
	[yY][eE][sS] | [yY]) docker system prune -a --volumes -f ;;
	*) echo "Aborted." ;;
	esac
}

# ------------------------------------
# Shell productivity
# ------------------------------------
alias reload='source ~/.bashrc' # reload shell config
shfmt_format() {
	if (($# == 0)); then
		echo 'Usage: shfmt_format FILE...'
		return 2
	fi
	shfmt -w "$@"
}
alias shfmt-format='shfmt_format'

# ------------------------------------
# System/CLI updates — see also: dotfiles update | dotfiles fu
# ------------------------------------
alias update-cursor='agent update'
alias update-codex='dotfiles update'
alias update-claude='claude update'

update-all() {
	dotfiles update
}

# ------------------------------------
# Utilities
# ------------------------------------
# Drop the old history-based alias when reloading an existing shell.
unalias alert 2>/dev/null || true
alert() {
	local status=$? icon=terminal label="${1:-Command finished}"
	if (($# > 1)); then
		printf 'Usage: alert ["label"]\n' >&2
		return 2
	fi
	((status == 0)) || icon=error
	local message="${label//[[:cntrl:]]/ } (exit $status)"
	if ! command -v notify-send >/dev/null || ! notify-send --urgency=low -i "$icon" -- "$message" 2>/dev/null; then
		printf '%s\n' "$message" >&2
	fi
	return "$status"
}

lab-shell() {
	if [[ "$OSTYPE" != darwin* && ! -x /usr/bin/bwrap ]]; then
		printf 'lab-shell requires /usr/bin/bwrap. No command ran.\n' >&2
		return 127
	fi
	if (($# == 0)); then
		if [[ ! -t 0 || ! -t 1 ]]; then
			printf 'Pass a command for redirected input or output, e.g. lab-shell bash -n.\n' >&2
			return 2
		fi
		# Give interactive Bash job control in its own terminal session.
		set -- /usr/bin/script -qec 'PS1="[offline lab] \w > " exec /bin/bash --noprofile --norc -i' /dev/null
	fi
	if [[ "$OSTYPE" == darwin* ]]; then
		/bin/bash "$DOTFILES_DIR/scripts/lab_container.sh" run "$@"
		return
	fi
	# Close host files and sockets before entering the new namespaces.
	/usr/bin/env -i PATH=/usr/bin:/bin HOME=/lab SHELL=/bin/bash LANG=C.UTF-8 \
		TERM="${TERM:-dumb}" HISTFILE=/dev/null \
		/usr/bin/python3 -IS -c '
import os, sys
os.closerange(3, max(map(int, os.listdir("/proc/self/fd"))) + 1)
os.execv(sys.argv[1], sys.argv[1:])
' /usr/bin/bwrap --unshare-all --die-with-parent --new-session --cap-drop ALL \
		--ro-bind /usr/bin /usr/bin --ro-bind /usr/lib /usr/lib \
		--ro-bind /usr/lib64 /usr/lib64 --ro-bind /usr/share /usr/share \
		--symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64 \
		--dev /dev --proc /proc --tmpfs /tmp --tmpfs /lab --chdir /lab -- "$@"
}

task-shell() {
	local alnum=abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789
	local pattern="^[$alnum][${alnum}_-]{0,63}$"
	if (($# != 1)) || [[ ! $1 =~ $pattern ]]; then
		printf 'Usage: task-shell NAME (1-64 letters, digits, underscores or hyphens, starting with a letter or digit)\n' >&2
		return 2
	fi
	if ! command -v tmux >/dev/null; then
		printf 'tmux is unavailable. Continuing in the plain shell.\n' >&2
		return 0
	fi

	local session="task-$1" target="=task-$1" directory
	if tmux has-session -t "$target" 2>/dev/null; then
		directory=$(tmux display-message -p -t "$target:" '#{session_path}') || return 1
		if [[ ! "$directory" -ef . ]]; then
			printf 'Task %s belongs to another directory. Return there or choose another name.\n' "$1" >&2
			return 1
		fi
	else
		tmux new-session -d -s "$session" -n ai-diff \; \
			split-window -dh -l 40% -t "$target:" \; \
			new-window -d -t "$target:" -n checks-logs \; \
			split-window -dh -t "$target:=checks-logs" || return 1
	fi

	if [[ -n ${TMUX:-} ]]; then
		tmux switch-client -t "$target"
	else
		tmux attach-session -t "$target"
	fi
}

# ------------------------------------
# Safety wrappers
# ------------------------------------
alias cp='cp -i' # prompt before overwrite
alias mv='mv -i' # prompt before overwrite
alias rm='rm -i' # prompt before removal
