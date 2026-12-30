#!/usr/bin/env bash
# shellcheck disable=SC2016  # Child-shell code.
# Docker, Portainer and lazydocker on a simulated Mac. docker and colima are
# stand-ins that keep their state in files; no container is ever started.
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$TEST_DIR/.." && pwd)"
# shellcheck source=tests/lib/harness.sh
source "$TEST_DIR/lib/harness.sh"
test_harness_init
PATH="$ORIGINAL_PATH"
export PATH
test_harness_report_init
# shellcheck source=tests/lib/macos.sh
source "$TEST_DIR/lib/macos.sh"

# docker_mac <name>: a Mac with no Docker. $D holds running, context, vm,
# container and calls.
docker_mac() {
	make_mac "$1"
	: >"$MAC/home/.hushlogin"
	D="$MAC/docker" APPS="$MAC/Applications"
	mkdir -p -- "$D" "$APPS" "$MAC/state/provides" "$MAC/brew/lib/docker/cli-plugins"
	: | tee "$D/calls" "$MAC/brew/lib/docker/cli-plugins/"{docker-buildx,docker-compose} >/dev/null
	cat >"$MAC/state/provides/docker" <<SH
#!/bin/sh
D="$D"
echo "docker \$*" >>"\$D/calls"
case "\$1 \$2" in
"--version ") echo 'Docker version 29.10.2, build fixture'; exit ;;
"context show") cat "\$D/context" 2>/dev/null || echo default; exit ;;
esac
[ -e "\$D/running" ] || { echo 'Cannot connect to the Docker daemon. Is the docker daemon running?' >&2; exit 1; }
case "\$1" in
version) echo 29.10.2 ;;
image) echo sha256:new ;;
ps) cat "\$D/container" 2>/dev/null ;;
create) echo portainer >"\$D/container" ;;
start) cat "\$D/container" ;;
inspect) echo 2026-10-21T05:53:38Z ;;
logs) [ ! -e "\$D/no-logs" ] || exit 1; echo 'starting HTTPS server' >&2 ;;
esac
exit 0
SH
	cat >"$MAC/state/provides/colima" <<SH
#!/bin/sh
D="$D"
echo "colima \$*" >>"\$D/calls"
case "\$1" in
list) cat "\$D/vm" 2>/dev/null ;;
start)
	[ ! -e "\$D/no-vm" ] || { echo 'virtualization is not supported' >&2; exit 1; }
	echo '{"name":"default","status":"Running"}' >"\$D/vm"
	echo colima >"\$D/context"; : >"\$D/running" ;;
esac
exit 0
SH
	chmod +x "$MAC/state/provides/"*
}

have_docker() { cp "$MAC/state/provides/docker" "$1/docker"; }

# install <components>: the real entry point, without the checkout update.
install() {
	on_mac DOTFILES_MAC_APPLICATIONS="$APPS" DOTFILES_COMPONENTS="$1" setsid --wait bash -c '
		export DOTFILES_SOURCE_ONLY=1
		set --
		source "'"$ROOT"'/scripts/install.sh"
		LOG_DIR="$HOME/log"
		dotfiles_repo_gate() { :; }
		install_lazydocker_from_github() { echo LAZYDOCKER; }
		main
	' </dev/null 2>&1
}

# cli <command> <code>: code inside a loaded dotfiles command.
cli() {
	on_mac DOTFILES_MAC_APPLICATIONS="$APPS" setsid --wait bash -c '
		export DOTFILES_SOURCE_ONLY=1
		set --
		source "'"$ROOT"'/bin/bin/dotfiles"
		dotfiles_load_command "'"$1"'"
		'"$2"'
	' </dev/null 2>&1
}

# aliases <code>: code after the shell shortcuts are read.
aliases() {
	on_mac DOTFILES_MAC_APPLICATIONS="$APPS" PATH="$MAC/brew/bin:$MAC/bin:$MAC_SYSTEM" DOTFILES_DIR="$ROOT" \
		bash -c 'source "$DOTFILES_DIR/bash/.bash_aliases"; '"$1" </dev/null 2>&1
}

untouched() { [[ ! -s "$FORBIDDEN" ]] || {
	cat "$FORBIDDEN" >&2
	return 1
}; }
mac_installed() { sort "$MAC/state/installed" | tr '\n' ' '; }

test_the_real_docker_is_out_of_reach() (
	docker_mac isolated
	local answer
	for answer in "$(cli status 'type -P docker colima || echo none')" "$(aliases 'type -P docker colima || echo none')" \
		"$(on_mac "$MAC/brew/bin/bash" -lc 'type -P docker colima || echo none' </dev/null 2>/dev/null)"; do
		[[ "$answer" == none ]] || return 1
	done
)

test_a_clean_mac_gets_colima_without_starting_it() (
	docker_mac clean
	local output name plugins="$MAC/home/.docker/cli-plugins"
	output="$(install docker,lazydocker)" || return 1
	[[ "$(mac_installed)" == 'colima docker docker-buildx docker-compose ' ]] || return 1
	[[ "$output" == *'start Docker with: colima start'* && "$output" == *LAZYDOCKER* ]] || return 1
	! grep -q '^colima start' "$D/calls" || return 1
	for name in docker-buildx docker-compose; do
		[[ "$(readlink "$plugins/$name")" == "$MAC/brew/lib/docker/cli-plugins/$name" ]] || return 1
	done
	[[ "$(stat -c %a "$MAC/home/.docker")" == 700 && ! -e "$MAC/home/.docker/config.json" ]] || return 1
	[[ "$(cli status _comp_probe_portainer)" == 'missing|Docker has not been started yet' ]] || return 1
	: >"$MAC/state/calls"
	output="$(install docker)" || return 1
	[[ "$output" == *'already installed'* ]] && ! grep -q '^install' "$MAC/state/calls" && untouched
)

test_plugins_that_work_are_kept() (
	docker_mac plugins
	local plugins="$MAC/home/.docker/cli-plugins"
	mkdir -p "$plugins"
	echo mine >"$plugins/docker-buildx"
	ln -s /Applications/Gone.app/docker-compose "$plugins/docker-compose"
	install docker >/dev/null || return 1
	[[ "$(<"$plugins/docker-buildx")" == mine && "$(readlink "$plugins/docker-compose")" == "$MAC/brew/"* ]]
)

test_an_existing_docker_is_left_alone() (
	local kind output
	for kind in app path context; do
		docker_mac "existing-$kind"
		case "$kind" in
		app) mkdir "$APPS/Docker.app" && have_docker "$MAC/brew/bin" ;;
		path) have_docker "$MAC/bin" ;;
		context) have_docker "$MAC/brew/bin" && echo work-server >"$D/context" ;;
		esac
		# Colima is there too, never used. It must not take over.
		cp "$MAC/state/provides/colima" "$MAC/brew/bin/"
		output="$(install docker,portainer)" || return 1
		[[ "$output" == *'Docker already provided by'* && "$output" == *'Docker is not running'* ]] || return 1
		[[ ! -s "$MAC/state/installed" && ! -e "$MAC/home/.docker" ]] || return 1
		! grep -q '^colima start\|context use' "$D/calls" || return 1
		[[ "$(cli status _comp_probe_portainer)" == 'check|Docker is not running' ]] && untouched || return 1
	done
)

test_an_app_that_was_never_opened_is_explained() (
	docker_mac unopened
	mkdir "$APPS/OrbStack.app"
	local output rc=0
	output="$(install docker)" || rc=$?
	[[ "$rc" -eq 4 && "$output" == *'OrbStack.app is installed'*'open it once'* && ! -s "$MAC/state/installed" ]] && untouched
)

test_portainer_makes_the_first_start_only() (
	docker_mac portainer
	local output
	output="$(install portainer)" || return 1
	[[ "$output" == *'Colima started'* && "$output" == *'Portainer installed (stopped'* ]] || return 1
	[[ "$(grep -c '^colima start' "$D/calls")" == 1 && "$(<"$D/container")" == portainer ]] || return 1
	grep -q -- '^docker create .*-v /var/run/docker.sock:/var/run/docker.sock -v portainer_data:/data' "$D/calls" || return 1
	! grep -q '^docker start' "$D/calls" || return 1
	[[ "$(cli status _comp_probe_portainer)" == installed* ]] || return 1
	# Stopped by the user: a later run leaves it stopped, and says so.
	rm "$D/running"
	output="$(install portainer)" || return 1
	[[ "$output" == *'Docker is not running'*'colima start'* && "$(grep -c '^colima start' "$D/calls")" == 1 ]] && untouched
)

test_a_machine_that_cannot_start_fails_the_component() (
	docker_mac no-vm
	: >"$D/no-vm"
	local output rc=0
	output="$(install portainer)" || rc=$?
	[[ "$rc" -eq 4 && "$output" == *'virtualization is not supported'* && "$output" == *'Component install failed: portainer'* ]] && untouched
)

test_shortcuts_never_ask_for_sudo() (
	docker_mac shortcuts
	have_docker "$MAC/brew/bin"
	cp "$MAC/state/provides/colima" "$MAC/brew/bin/"
	local output rc=0
	echo colima-work >"$D/context"
	output="$(aliases 'dpot')" || rc=$?
	[[ "$rc" -eq 1 && "$output" == *'Cannot connect'*'To start it: colima start work' ]] || return 1
	: >"$D/running" && echo portainer >"$D/container"
	[[ "$(aliases 'dpot && dpotstop')" == *'started at https://localhost:9443'*'Portainer stopped' ]] || return 1
	: >"$D/no-logs"
	[[ "$(aliases 'sleep() { :; }; dpot')" == *'docker logs portainer'* ]] && untouched
)

test_updates_cover_the_docker_packages() (
	docker_mac update
	install docker >/dev/null || return 1
	echo colima >"$MAC/state/outdated"
	cli update 'upgrade_homebrew' >/dev/null || return 1
	grep -qx 'upgrade --formula colima' "$MAC/state/calls" && untouched
)

# Nothing below may run if the machine's own Docker can be reached.
if ! test_the_real_docker_is_out_of_reach; then
	printf 'not ok - the simulated Mac can see a real Docker\n' >&2
	exit 1
fi
check 'a clean Mac gets Colima and the Docker command, not started' test_a_clean_mac_gets_colima_without_starting_it
check 'a working Docker plugin is kept and a dead link replaced' test_plugins_that_work_are_kept
check 'an existing Docker and its context are left alone' test_an_existing_docker_is_left_alone
check 'a Docker app that was never opened is explained' test_an_app_that_was_never_opened_is_explained
check 'Portainer makes the first start and no other' test_portainer_makes_the_first_start_only
check 'a virtual machine that cannot start fails Portainer' test_a_machine_that_cannot_start_fails_the_component
check 'the shortcuts never ask for sudo' test_shortcuts_never_ask_for_sudo
check 'updates cover the Docker packages' test_updates_cover_the_docker_packages

finish_tests
