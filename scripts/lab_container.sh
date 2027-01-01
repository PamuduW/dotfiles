#!/usr/bin/env bash
# The offline labs on a Mac, which has no Bubblewrap: one throwaway container
# in the Linux virtual machine that Docker already uses there.
#   lab_container.sh setup            build the image; the only step online
#   lab_container.sh run COMMAND...   run it with no network and no host files
# Anything missing stops it. Nothing ever runs on the Mac itself instead.
set -euo pipefail

here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/docker.sh
source "$here/lib/docker.sh"
name=dotfiles-lab
container="$name-$$"

lab_refuse() {
	printf '%s No command ran.\n' "$1" >&2
	exit 127
}

lab_image() {
	local sum
	if command -v sha256sum >/dev/null 2>&1; then
		sum="$(sha256sum <"$here/lab/Dockerfile")"
	else
		sum="$(shasum -a 256 <"$here/lab/Dockerfile")"
	fi
	printf '%s:%s\n' "$name" "${sum:0:16}"
}

lab_require_docker() {
	local endpoint
	command -v docker >/dev/null 2>&1 ||
		lab_refuse 'The offline lab needs Docker on a Mac. Install the Docker component from dotfiles menu.'
	# A Docker on another machine would receive whatever is typed into the lab.
	endpoint="$(docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null)" || endpoint=''
	[[ "$endpoint" == unix://* ]] || lab_refuse 'The offline lab uses only a Docker on this machine.'
	docker version --format '{{.Server.Version}}' >/dev/null 2>&1 ||
		lab_refuse "Docker is not running. Start it with: $(docker_mac_start_hint)."
}

lab_setup() {
	local wanted old
	lab_require_docker
	wanted="$(lab_image)"
	if docker image inspect "$wanted" >/dev/null 2>&1; then
		printf 'Offline lab ready.\n'
		return 0
	fi
	# The recipe uses no file of its folder, so Docker is sent none.
	docker build --tag "$wanted" - <"$here/lab/Dockerfile"
	for old in $(docker image ls --format '{{.Repository}}:{{.Tag}}' "$name"); do
		[[ "$old" == "$wanted" ]] || docker image rm "$old" >/dev/null || true
	done
	printf 'Offline lab ready.\n'
}

# A lab whose terminal was killed cannot remove its own container.
lab_remove_abandoned() {
	local id owner
	docker ps --all --filter "label=$name" --format "{{.ID}} {{.Label \"$name\"}}" |
		while read -r id owner; do
			kill -0 "$owner" 2>/dev/null || docker rm --force "$id" >/dev/null 2>&1 </dev/null || true
		done
}

lab_run() {
	local wanted terminal=dumb
	local -a streams=(--interactive)
	lab_require_docker
	wanted="$(lab_image)"
	docker image inspect "$wanted" >/dev/null 2>&1 ||
		lab_refuse 'The offline lab is not set up. While online, run: cloud-lab --setup.'
	lab_remove_abandoned
	if [[ -t 0 && -t 1 ]]; then
		terminal=xterm-256color
		# Docker's own detach keys would swallow Ctrl-P, which recalls a command.
		streams+=(--tty --detach-keys 'ctrl-@,ctrl-@')
	fi
	# Docker's client restores the terminal before it ends, so wait for it.
	trap 'docker rm --force "$container" >/dev/null 2>&1 || true; wait' EXIT
	trap 'exit 129' HUP
	trap 'exit 130' INT
	trap 'exit 143' TERM
	# `env -i` also drops the proxy settings that Docker adds from its own file.
	# Beside this shell rather than in front of it, so a signal is acted on at
	# once: Docker's client would hold it until the command in the lab ends.
	docker run --rm --sig-proxy=false --pull never --name "$container" --label "$name=$$" "${streams[@]}" \
		--network none --read-only --cap-drop ALL --security-opt no-new-privileges \
		--user 65534:65534 --pids-limit 256 --memory 1g --log-driver none --hostname lab \
		--tmpfs /tmp:exec,mode=1777 --tmpfs /lab:exec,mode=1777 --workdir /lab \
		"$wanted" /usr/bin/env -i PATH=/lab/bin:/tools:/usr/bin:/bin HOME=/lab SHELL=/bin/bash \
		LANG=C.UTF-8 TERM="$terminal" HISTFILE=/dev/null CODEX_HOME=/lab/.codex "$@" <&0 &
	wait "$!"
}

case "${1:-}" in
setup) lab_setup ;;
run)
	shift
	(($#)) || lab_refuse 'No command was given.'
	lab_run "$@"
	;;
*)
	printf 'Usage: lab_container.sh setup | run COMMAND...\n' >&2
	exit 64
	;;
esac
