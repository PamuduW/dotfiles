#!/usr/bin/env bash
# When the labs' container must refuse, and what it asks Docker for. Docker is
# a stand-in here; the lab workflow checks the isolation in a real one.
set -euo pipefail
repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
lab="$repo/scripts/lab_container.sh"
fixture="$(mktemp -d)"
trap 'rm -rf -- "$fixture"' EXIT
mkdir "$fixture/bin" "$fixture/home"
export HOME="$fixture/home" CALLS="$fixture/calls"
unset DOCKER_HOST DOCKER_CONTEXT
cat >"$fixture/bin/docker" <<'DOCKER'
#!/usr/bin/env bash
printf '%s\n' "$*" >>"$CALLS"
case "$1 ${2:-}" in
"context inspect") echo "${ENDPOINT-unix:///run/docker.sock}" ;;
"context show") echo colima ;;
"version "*) [[ -z "${STOPPED:-}" ]] ;;
"image inspect") [[ -z "${NO_IMAGE:-}" ]] ;;
"image ls") printf 'dotfiles-lab:old\n%s\n' "$(sed -n 's/^build --tag \([^ ]*\) -$/\1/p' "$CALLS")" ;;
"build "*) cat >"$CALLS.recipe"; exit "${BUILD:-0}" ;;
"ps "*) printf 'aaa 999999999\nbbb %s\n' "$PPID" ;;
"run "*) exit "${RESULT:-0}" ;;
esac
DOCKER
chmod +x "$fixture/bin/docker"
fail() {
	printf 'not ok - %s\n' "$1" >&2
	exit 1
}
# refuses NAME MESSAGE [VAR=VALUE...]
refuses() {
	local label="$1" message="$2" out rc=0
	shift 2
	: >"$CALLS"
	out="$(env PATH="$fixture/bin:$PATH" "$@" bash "$lab" run touch "$fixture/escaped" 2>&1)" || rc=$?
	[[ "$rc" == 127 && "$out" == *"$message"*'No command ran.' ]] || fail "$label: $rc $out"
	! grep -q '^run' "$CALLS" || fail "$label started a container"
	[[ ! -e "$fixture/escaped" ]] || fail "$label ran the command here"
	printf 'ok - refuses: %s\n' "$label"
}
refuses 'Docker is stopped' 'colima start' STOPPED=1
refuses 'not set up' 'cloud-lab --setup' NO_IMAGE=1
refuses 'Docker on another machine' 'only a Docker on this machine' ENDPOINT=ssh://box
refuses 'unknown Docker' 'only a Docker on this machine' ENDPOINT=
mkdir "$fixture/few"
for tool in bash dirname; do ln -s "$(command -v "$tool")" "$fixture/few/$tool"; done
refuses 'no Docker' 'Install the Docker component' PATH="$fixture/few"

: >"$CALLS"
rc=0
PATH="$fixture/bin:$PATH" RESULT=37 bash "$lab" run some 'two words' </dev/null || rc=$?
[[ "$rc" == 37 ]] || fail "exit status: $rc"
run="$(grep '^run' "$CALLS")"
for flag in '--rm' '--pull never' '--network none' '--read-only' '--cap-drop ALL' '--user 65534:65534' \
	'--security-opt no-new-privileges' '--log-driver none' 'env -i ' 'some two words'; do
	[[ "$run" == *"$flag"* ]] || fail "missing $flag: $run"
done
for flag in '--volume' ' -v ' '--mount' '--privileged' '--tty' '--env'; do
	[[ "$run" != *"$flag"* ]] || fail "unexpected $flag: $run"
done
grep -q '^rm --force aaa$' "$CALLS" || fail 'an abandoned lab stays'
! grep -q '^rm --force bbb$' "$CALLS" || fail 'another open lab was removed'
printf 'ok - a lab gets no network, files or privileges, and leaves nothing behind\n'

: >"$CALLS"
PATH="$fixture/bin:$PATH" bash "$lab" setup >/dev/null
! grep -q '^build' "$CALLS" || fail 'a second setup built again'
PATH="$fixture/bin:$PATH" NO_IMAGE=1 bash "$lab" setup >/dev/null
cmp "$CALLS.recipe" "$repo/scripts/lab/Dockerfile"
[[ "$(grep '^image rm' "$CALLS")" == 'image rm dotfiles-lab:old' ]] || fail 'the earlier image'
: >"$CALLS"
if PATH="$fixture/bin:$PATH" NO_IMAGE=1 BUILD=1 bash "$lab" setup >/dev/null 2>&1; then fail 'a failed build'; fi
! grep -q '^image rm' "$CALLS" || fail 'a failed build removed the earlier image'
if grep "^FROM" "$repo/scripts/lab/Dockerfile" | grep -qv "@sha256:[0-9a-f]\{64\}"; then fail "base image is not pinned"; fi
printf 'ok - setup builds the pinned recipe once and keeps a working image\n'

# A simulated Mac goes to the container, never to Bubblewrap or the host.
# shellcheck source=bash/.bash_aliases
source "$repo/bash/.bash_aliases"
OSTYPE=darwin25
: >"$CALLS"
rc=0
out="$(PATH="$fixture/bin:$PATH" STOPPED=1 lab-shell touch "$fixture/escaped" 2>&1)" || rc=$?
[[ "$rc" == 127 && "$out" == *'No command ran.' && ! -e "$fixture/escaped" ]] || fail "lab-shell on a Mac: $rc $out"
rc=0
lab-shell </dev/null 2>/dev/null || rc=$?
[[ "$rc" == 2 ]] || fail "lab-shell without a terminal: $rc"
printf 'ok - lab-shell on a simulated Mac uses the container\n'

[[ "${DOTFILES_TEST_LAB:-}" == container ]] || exit 0

# From here on a real Docker, with `cloud-lab --setup` already done.
mkdir "$HOME/.docker"
echo '{"proxies":{"default":{"httpProxy":"http://user:synthetic@proxy.invalid"}}}' >"$HOME/.docker/config.json"
echo private >"$fixture/marker"
# shellcheck disable=SC2016  # Evaluated inside the lab.
bash "$lab" run bash -euc '
	grep -qx "CapEff:	0000000000000000" /proc/self/status
	grep -qx "NoNewPrivs:	1" /proc/self/status
	[[ $(id -u) == 65534 && $(ls /sys/class/net) == lo ]]
	[[ ! -e $1 && ! -e /home/*/* && ! -e /Users && ! -e /var/run/docker.sock ]]
	! env | grep -qi "proxy\|synthetic"
	! tr "\0" "\n" </proc/1/environ | grep -qi "proxy\|synthetic"
	! touch /etc/x /usr/bin/x /x 2>/dev/null
	! timeout 3 bash -c "echo >/dev/tcp/1.1.1.1/53" 2>/dev/null
	! python3 -c "import socket; socket.getaddrinfo(\"example.com\", 80)" 2>/dev/null
	kubectl version --client >/dev/null
	[[ $(helm version --template "{{.Version}}") == v4.1.3 ]]
	echo "echo \$((6 * 7))" | shellcheck -s bash - && echo "{}" | jq -e . >/dev/null
' _ "$fixture/marker" || fail 'isolation in a real container'
printf 'ok - a real container has no network, privileges, host files or proxy settings\n'

mine() { docker ps --all --quiet --filter "label=dotfiles-lab=$1"; }
appears() {
	local n
	for ((n = 0; n < 50; n++)); do
		[[ -z "$(docker ps --quiet --filter "label=dotfiles-lab=$1")" ]] || return 0
		sleep 0.2
	done
	return 1
}
for signal in TERM HUP KILL; do
	setsid bash "$lab" run sleep 60 </dev/null >/dev/null 2>&1 &
	pid=$!
	appears "$pid" || fail "the lab for $signal did not start"
	# A closed terminal signals the whole group; KILL reaches only the launcher.
	if [[ "$signal" == KILL ]]; then kill -KILL "$pid"; else kill "-$signal" -- "-$pid"; fi
	start=$SECONDS
	wait "$pid" 2>/dev/null || true
	((SECONDS - start < 20)) || fail "a lab ended by $signal waited for its command"
	if [[ "$signal" == KILL ]]; then
		[[ -n "$(mine "$pid")" ]] || fail 'the killed lab left no container to test with'
		bash "$lab" run true
	fi
	[[ -z "$(mine "$pid")" ]] || fail "a lab ended by $signal stays"
done
printf 'ok - no container outlives its lab, or the next one\n'
