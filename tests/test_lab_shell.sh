#!/usr/bin/env bash
# shellcheck disable=SC1091
set -euo pipefail
repo="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
source "$repo/bash/.bash_aliases"
declare -F lab-shell >/dev/null || {
	echo 'missing lab-shell' >&2; exit 1
}

# DOTFILES_TEST_LAB=container checks the Mac's container instead, in a real
# Docker. This is then a simulated Mac on Linux.
pretend=:
if [[ "${DOTFILES_TEST_LAB:-}" == container ]]; then
	pretend='OSTYPE=darwin25'
	OSTYPE=darwin25
elif [[ ! -x /usr/bin/bwrap ]] || ! /usr/bin/bwrap --unshare-all --ro-bind /usr /usr --symlink usr/lib64 /lib64 --symlink usr/lib /lib /usr/bin/true 2>/dev/null; then
	if lab-shell /bin/true; then exit 1; fi
	echo 'ok - unavailable namespaces or Bubblewrap prevent lab execution'
	exit 0
fi

if [[ ! -x /usr/bin/script ]]; then exit 1; fi
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
cd "$fixture"
export HOME="$fixture" XDG_CONFIG_HOME="$fixture" KUBECONFIG="$fixture/kube"
export GITLAB_MCP_READ_TOKEN=synthetic AWS_PROFILE=fixture SSH_AUTH_SOCK="$fixture/socket"
printf 'private fixture\n' >marker
net=$(readlink /proc/self/ns/net)
# shellcheck disable=SC2016  # Evaluate variables inside the lab.
lab-shell bash -euc '
	[[ $PWD == /lab && $HOME == /lab ]]
	[[ ! -v XDG_CONFIG_HOME && ! -v KUBECONFIG && ! -v SSH_AUTH_SOCK ]]
	[[ ! -v AWS_PROFILE && ! -v GITLAB_MCP_READ_TOKEN ]]
	[[ ! -e "$1/marker" && ! -e /mnt/c && ! -e /run/docker.sock ]]
	[[ $(readlink /proc/self/ns/net) != "$2" ]]
	[[ ! -w /usr/bin ]]
	[[ ! -e /proc/self/fd/9 ]]
	touch local-only
' bash "$fixture" "$net" 9<marker
export GITLAB_MCP_READ_TOKEN=rotated
lab-shell bash -c '[[ ! -e local-only && ! -v GITLAB_MCP_READ_TOKEN ]]'
[[ $GITLAB_MCP_READ_TOKEN == rotated && ! -e local-only ]]
[[ $(printf 'input\n' | lab-shell cat) == input ]]
if printf "true\n" | lab-shell 2>/dev/null; then exit 1; fi
status=0
lab-shell bash -c 'exit 37' || status=$?
[[ $status == 37 ]]
printf 'ok - lab-shell isolates files, credentials and network and preserves stdin and status\n'
cd "$repo"
terminal=$(printf 'exit\n' | env -i PATH=/usr/bin:/bin HOME="$fixture" SHELL=/bin/bash TERM=xterm timeout 8 script -qec '/bin/bash --noprofile --norc -c "source ./bash/.bash_aliases && '"$pretend"' && lab-shell"' /dev/null)
[[ "$terminal" == *'[offline lab]'* ]]
