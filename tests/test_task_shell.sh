#!/usr/bin/env bash
# shellcheck disable=SC1091
set -euo pipefail
repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo/tests/lib/harness.sh"
test_harness_init
trap test_harness_cleanup EXIT
source "$repo/bash/.bash_aliases"

PATH="$HOME/no-tools" task-shell example 2>"$HOME/fallback"
[[ "$(<"$HOME/fallback")" == *"plain shell"* ]]
if PATH="$HOME/no-tools" task-shell café 2>/dev/null; then exit 1; fi
if PATH="$HOME/no-tools" task-shell "bad:name" 2>/dev/null; then exit 1; fi
if PATH="$HOME/no-tools" task-shell one two 2>/dev/null; then exit 1; fi
printf 'ok - task-shell validates names and leaves a plain shell without tmux\n'

if ! command -v tmux >/dev/null; then
	printf 'tmux unavailable, cannot exercise real session layout\n'
	exit 0
fi

expected_locale=${LC_ALL:-}
tmux_dir="$(dirname -- "$(type -P tmux)")"
# Give the disposable server no inherited client, configuration or credentials.
tmux() {
	[[ "${LC_ALL:-}" == "$expected_locale" ]] || exit 1
	case "$1" in
	attach-session | switch-client)
		printf '%s\n' "$*" >"$HOME/action"
		return
		;;
	esac
	env -i HOME="$HOME" PATH="/usr/bin:/bin:$tmux_dir" SHELL=/bin/bash tmux -S "$HOME/socket" -f /dev/null "$@"
}
unset TMUX
tmux new-session -ds seed 'sleep 60' \; set-option -g default-command 'sleep 60' \; set-option -g base-index 1
trap 'tmux kill-server || true; test_harness_cleanup' EXIT
mkdir "$HOME/repo #{pid} example"
# tmux reports the real path, and a Mac's temporary folder is behind a link.
cd -P "$HOME/repo #{pid} example"
task-shell ABC-120
task-shell ABC-12
[[ "$(<"$HOME/action")" == 'attach-session -t =task-ABC-12' ]]
panes() {
	tmux list-panes -s -t =task-ABC-12 -F '#{window_name} #{pane_current_path}'
}
[[ "$(panes)" == "$(printf '%s %s\n' ai-diff "$PWD" ai-diff "$PWD" checks-logs "$PWD" checks-logs "$PWD")" ]]
tmux rename-window -t '=task-ABC-12:=ai-diff' custom
before=$(panes)
TMUX=inside task-shell ABC-12
[[ "$(<"$HOME/action")" == 'switch-client -t =task-ABC-12' && "$(panes)" == "$before" ]]
cd "$HOME"
if task-shell ABC-12 2>/dev/null; then exit 1; fi
[[ "$(<"$HOME/action")" == 'switch-client -t =task-ABC-12' ]]
printf 'ok - task-shell creates four panes and resumes the exact task without resetting it\n'
