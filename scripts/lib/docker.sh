# shellcheck shell=bash
# Docker CLI helpers, also loaded by the shell aliases. On Linux: try bare
# docker, then sudo docker. On a Mac the daemon belongs to the user, so sudo
# would only hide that it is stopped.

_docker_on_mac() { [[ "${OSTYPE:-}" == darwin* ]]; }

run_docker() {
	if _docker_on_mac && command -v docker >/dev/null 2>&1; then
		docker "$@"
		return $?
	fi
	if command -v docker >/dev/null 2>&1 && docker "$@" 2>/dev/null; then
		return 0
	fi
	if command -v docker >/dev/null 2>&1; then
		sudo docker "$@"
		return $?
	fi
	printf 'docker: command not found\n' >&2
	return 127
}

# Names the Docker a Mac already has, other than Homebrew's client with Colima.
# Fails when there is none.
docker_mac_existing() {
	local app dir context path
	if [[ -n "${DOCKER_HOST:-}${DOCKER_CONTEXT:-}" ]]; then
		printf 'DOCKER_HOST or DOCKER_CONTEXT\n'
		return 0
	fi
	for app in Docker OrbStack 'Rancher Desktop' 'Podman Desktop'; do
		for dir in "${DOTFILES_MAC_APPLICATIONS:-/Applications}" "$HOME/Applications"; do
			[[ -d "$dir/$app.app" ]] || continue
			printf '%s.app\n' "$app"
			return 0
		done
	done
	path="$(type -P docker)" || return 1
	if [[ "$path" != "${HOMEBREW_PREFIX:-/opt/homebrew}"/* ]]; then
		printf '%s\n' "$path"
		return 0
	fi
	context="$(docker context show 2>/dev/null)"
	case "$context" in
	'' | default | colima | colima-*) return 1 ;;
	esac
	printf 'the Docker context %s\n' "$context"
}

# Colima is this Mac's Docker and has no virtual machine yet.
docker_mac_never_started() {
	local machines
	! docker_mac_existing >/dev/null && command -v colima >/dev/null 2>&1 &&
		machines="$(colima list --json 2>/dev/null)" && [[ -z "$machines" ]]
}

docker_mac_start_hint() {
	local context
	context="$(docker context show 2>/dev/null)"
	case "$context" in
	colima-*) printf 'colima start %s\n' "${context#colima-}" ;;
	colima) printf 'colima start\n' ;;
	*)
		if context="$(docker_mac_existing)"; then
			printf 'open or start the Docker you use (%s)\n' "$context"
		else
			printf 'colima start\n'
		fi
		;;
	esac
}
