#!/bin/bash
set -euo pipefail
root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
launcher="$root/bin/bin/cloud-lab"
python3 -I "$root/tests/test_cloud_lab.py"
# shellcheck source=scripts/lib/installers/stow.sh
source "$root/scripts/lib/installers/stow.sh"
_dotfiles_managed_targets | grep -Fx 'bin/bin/cloud-lab'
fixture=$(mktemp -d)
trap 'rm -rf -- "$fixture"' EXIT
mkdir -p "$fixture/repo"/{.git,.codex,sub}
cd "$fixture/repo/sub"
echo HOST_GUIDE_MARKER >../AGENTS.md
echo HOST_NESTED_MARKER >AGENTS.md
echo '[mcp_servers.host_fixture]
command = "/bin/false"' >../.codex/config.toml
export CODEX_HOME="$fixture/repo/.codex" AWS_PROFILE=host-marker KUBECONFIG="$fixture/kube"
export SSH_AUTH_SOCK="$fixture/socket" CLOUD_TEST_ROOT="$fixture"
export HOME="$fixture/home"
mkdir "$HOME"
session() {
	timeout 25 script -qec "\"$launcher\" ${1:-ports}" /dev/null
}
# As in test_lab_shell.sh: the Mac's container, on a simulated Mac.
if [[ "${DOTFILES_TEST_LAB:-}" == container ]]; then
	launcher="$fixture/cloud-lab"
	cat >"$launcher" <<END
#!/usr/bin/python3 -I
import runpy, sys
sys.platform = "darwin"
runpy.run_path("$root/scripts/cloud_lab.py", run_name="__main__")
END
	chmod +x "$launcher"
elif ! /usr/bin/bwrap --unshare-all --ro-bind /usr /usr --symlink usr/lib64 /lib64 --symlink usr/lib /lib /usr/bin/true 2>/dev/null; then
	rc=0
	printf 'exit 0\n' | session || rc=$?
	[[ $rc == 1 ]]
	echo 'ok - without Bubblewrap or namespaces the lab refuses to open'
	exit 0
fi
net=$(readlink /proc/self/ns/net)
first=$(printf '%s\n' \
	'[[ ! -v AWS_PROFILE && ! -v KUBECONFIG && ! -v SSH_AUTH_SOCK && ! -e /tools/codex ]] || exit 1' \
	'check' \
	"test \$(readlink /proc/self/ns/net) != '$net' || exit 1" \
	'[[ $HOME == /lab && $PWD == /lab && ! -e /mnt/c && ! -e /run/docker.sock ]] || exit 1' \
	'touch scratch' \
	'echo invalid >service.yaml' \
	'check' \
	'exit 0' | session)
[[ $first == *'Try again'* && $first == *'Invalid'* ]]
second=$(printf '%s\n' \
	'test ! -e scratch || exit 1' \
	'check' \
	'sed -i "s/targetPort: 9000/targetPort: 8080/" service.yaml' \
	'check || exit 1' \
	'sed -i "s/targetPort: 8080/targetPort: http # named port/" service.yaml' \
	'check || exit 1' \
	'sed -i "s/port: 80/port: 81/" service.yaml' \
	'if check; then exit 1; fi' \
	'exit 0' | session)
[[ $second == *'Try again'* && $second == *'Solved'* && $second == *'to http'* ]]
[[ ! -e scratch && ! -e service.yaml && $(cat AGENTS.md) == HOST_NESTED_MARKER ]]
echo 'Passed isolation, invalid input, repair and fresh session checks.'

exercise() {
	local topic=$1 file=$2 before=$3 after=$4 wrong=${5:-wrong} output
	output=$(printf '%s\n' \
		'if check; then exit 1; fi' \
		"sed -i 's|$before|$wrong|' $file" \
		'if check; then exit 1; fi' \
		"echo PRIVATE_EDIT >$file" \
		'if check; then exit 1; fi' \
		'coach > /tmp/chat && grep -q "Cloud Coach" /tmp/chat || exit 1' \
		'if grep -q PRIVATE_EDIT /tmp/chat; then exit 1; fi' \
		'test ! -e scratch || exit 1' \
		'exit 0' | session "$topic")
	[[ $output == *'Try again'* && $output == *'Invalid'* ]]
	output=$(printf '%s\n' \
		"sed -i 's|$before|$after|' $file" \
		'check || exit 1' \
		"echo 'extra: true' >>$file" \
		'if check; then exit 1; fi' \
		'exit 0' | session "$topic")
	[[ $output == *'Solved'* && $output == *'Invalid'* ]]
	if [[ $topic == helm ]]; then
		if [[ $("$launcher" helm --preview) == *"Helm render enabled"* ]]; then
			[[ $output == *"Helm rendered"* ]]
		else
			[[ $output == *"Static check only"* ]]
		fi
	fi
	echo "Passed $topic and unscored handoff checks."
}
exercise selectors service.yaml 'track: stable' 'track: green'
exercise readiness pod.yaml /missing /ready
exercise kube-pull deployment.yaml 'name: blue-pull' 'name: green-pull' 'name: green-reports'
exercise helm override.yaml 'targetPort: 9000' 'targetPort: 8080'
exercise eks deployment.yaml 'serviceAccountName: default' 'serviceAccountName: report-reader' 'serviceAccountName: node-role'
exercise eks-pull node-policy.yaml 'Action: ecr:DescribeImages' 'Action: ecr:GetDownloadUrlForLayer' 'Action: ecr:*'
exercise gke binding.yaml 'ns/blue/sa/reporter' 'ns/green/sa/reporter' 'ns/green/sa/default'
exercise gke-pull repository.yaml 'old-nodes@' 'orders-nodes@' 'reporter@'
verify_recovery() {
	local topic=$1 repair=$2 correct=$3 output
	output=$(printf '%s\n' \
		"$repair" \
		'if check; then exit 1; fi' "if check $((3 - correct)); then exit 1; fi" \
		"check $correct || exit 1" 'exit 0' | session "$topic --level 3")
	[[ $output == *'Level 3'* && $output == *'Solved'* && $output == *'check 2'* ]]
	echo "Passed $topic recovery choice."
}
verify_recovery ports 'sed -i "s/9000/8080/" service.yaml' 2
verify_recovery kube-pull 'sed -i "s/blue-pull/green-pull/" deployment.yaml' 2
verify_recovery eks-pull 'sed -i "s/DescribeImages/GetDownloadUrlForLayer/" node-policy.yaml' 1
verify_recovery gke-pull 'sed -i "s/old-nodes@/orders-nodes@/" repository.yaml' 2
