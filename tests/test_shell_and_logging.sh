#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2317  # Loader paths and indirect test doubles.
# The stowed shell configuration and the action log.
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$TEST_DIR/.." && pwd)"
source "$TEST_DIR/lib/harness.sh"
test_harness_init
test_harness_report_init
source "$TEST_DIR/lib/dotfiles_env.sh"

test_update_all_calls_supported_command() (
	local calls="$TEST_HARNESS_ROOT/update-all-calls"
	: >"$calls"
	dotfiles() { printf '%s\n' "$*" >>"$calls"; }
	DOTFILES_DIR="$REPO_DIR"
	source "$REPO_DIR/bash/.bash_aliases"
	update-all
	[[ "$(<"$calls")" == 'update' ]]
)

test_update_codex_routes_through_dotfiles_update() (
	DOTFILES_DIR="$REPO_DIR"
	source "$REPO_DIR/bash/.bash_aliases"
	[[ "$(alias update-codex)" == "alias update-codex='dotfiles update'" ]]
)

test_update_copilot_alias_is_absent() (
	DOTFILES_DIR="$REPO_DIR"
	source "$REPO_DIR/bash/.bash_aliases"
	! alias update-copilot >/dev/null 2>&1
)

test_bashrc_registers_prompt_hook_once() (
	local fake_home="$TEST_HARNESS_ROOT/bashrc-home"
	local fake_bin="$TEST_HARNESS_ROOT/bashrc-bin"
	local command_name output count
	mkdir -p "$fake_home" "$fake_bin"
	for command_name in fzf zoxide direnv; do
		printf '#!/usr/bin/env bash\nexit 0\n' >"$fake_bin/$command_name"
		chmod +x "$fake_bin/$command_name"
	done
	output="$(HOME="$fake_home" PATH="$fake_bin:/usr/bin:/bin" timeout 5 \
		bash --noprofile --norc -ic "source '$REPO_DIR/bash/.bashrc'; source '$REPO_DIR/bash/.bashrc'; declare -p PROMPT_COMMAND" 2>/dev/null)"
	count="$(grep -o '__dotfiles_prompt_command' <<<"$output" | wc -l | tr -d ' ')"
	[[ "$count" == 1 ]]
)

test_bashrc_turns_off_boost_flag_fetching_for_every_shell() (
	# Boost's flag refresh sends the Git email and repository name to JFrog
	# whenever its cache expires, from any agent hook. Every flag is pinned
	# locally, so the fetch changes nothing; it is turned off. Non-interactive
	# shells (an editor's WSL server) must get it too, so it sits above the
	# interactive guard.
	local fake_home="$TEST_HARNESS_ROOT/bashrc-boost-home" output
	mkdir -p "$fake_home"
	output="$(HOME="$fake_home" PATH="/usr/bin:/bin" timeout 5 \
		bash --noprofile --norc -c "source '$REPO_DIR/bash/.bashrc'; printf '%s' \"\${BOOST_FEATURE_FLAGS_DISABLE:-}\"" 2>/dev/null)"
	[[ "$output" == 1 ]]
)

test_codex_shortcuts_use_exact_approval_contracts() (
	local fake_home="$TEST_HARNESS_ROOT/shortcut-home"
	local fake_bin="$TEST_HARNESS_ROOT/shortcut-bin"
	local work_dir="$TEST_HARNESS_ROOT/project with spaces"
	local calls="$TEST_HARNESS_ROOT/codex-shortcut.calls"
	local command_name host_line token
	mkdir -p "$fake_home" "$fake_bin" "$work_dir"
	: >"$calls"
	for command_name in fzf zoxide direnv; do
		printf '#!/usr/bin/env bash\nexit 0\n' >"$fake_bin/$command_name"
		chmod +x "$fake_bin/$command_name"
	done
	export TEST_BASHRC="$REPO_DIR/bash/.bashrc" TEST_SHORTCUT_DIR="$work_dir" TEST_CODEX_CALLS="$calls"
	# shellcheck disable=SC2016  # Variables expand inside the child interactive shell.
	HOME="$fake_home" PATH="$fake_bin:/usr/bin:/bin" timeout 5 bash --noprofile --norc -ic '
		source "$TEST_BASHRC"
		codex() {
			printf "%s" "$TEST_CALL_LABEL" >>"$TEST_CODEX_CALLS"
			printf "|%s" "$@" >>"$TEST_CODEX_CALLS"
			printf "\n" >>"$TEST_CODEX_CALLS"
		}
		cd -- "$TEST_SHORTCUT_DIR"
		TEST_CALL_LABEL=codex-safe codex-safe --user-flag "two words"
		TEST_CALL_LABEL=codex-host codex-host --user-flag "two words"
	' 2>/dev/null

	[[ "$(sed -n '1p' "$calls")" == "codex-safe|-C|$work_dir|-s|workspace-write|-a|on-request|--user-flag|two words" ]] || return 1
	host_line="$(sed -n '2p' "$calls")"
	[[ "$host_line" == "codex-host|-C|$work_dir|--approve-for-me|--user-flag|two words" ]] || return 1
	for token in -s --sandbox -a --ask-for-approval danger-full-access on-request; do
		[[ "|$host_line|" != *"|$token|"* ]] || return 1
	done
)

test_action_log_retains_only_the_newest_logs() (
	local probe_dir i
	probe_dir="$TEST_HARNESS_ROOT/action-log-retention"
	mkdir -p "$probe_dir/log"
	for i in $(seq -w 1 25); do
		: >"$probe_dir/log/2026-01-01_00-00-${i}.log"
	done
	# Backdated: a real orphan is left by a dead run, so it is older than the
	# grace that protects a capture whose lock holder is still starting up.
	: >"$probe_dir/log/orphan.log.raw"
	touch -d '2 hours ago' -- "$probe_dir/log/orphan.log.raw"
	(
		DOTFILES_DIR="$probe_dir"
		DOTFILES_LOG_RETAIN=20
		# shellcheck source=scripts/lib/action_log.sh
		source "$REPO_DIR/scripts/lib/action_log.sh"
		_prune_action_logs
	)
	[[ "$(find "$probe_dir/log" -maxdepth 1 -name '*.log' | wc -l)" -eq 20 ]] || return 1
	[[ ! -e "$probe_dir/log/orphan.log.raw" ]] || return 1
	# Retention keeps the newest names, so the oldest must be the ones dropped.
	[[ -e "$probe_dir/log/2026-01-01_00-00-25.log" ]] || return 1
	[[ ! -e "$probe_dir/log/2026-01-01_00-00-01.log" ]]
)

test_prompt_git_states() (
	local repo="$TEST_HARNESS_ROOT/prompt" script="$TEST_HARNESS_ROOT/render.sh"
	mkdir -p "$repo"
	cat >"$script" <<'BASH'
source "$TEST_BASHRC"
set -e
HISTFILE="$HOME/.bash_history"
: >"$HISTFILE"
git() {
	printf '%s:%s\n' "${GIT_OPTIONAL_LOCKS-unset}" "$1" >>"$TEST_COMMAND_LOG"
	/usr/bin/git "$@"
}
render() {
	local expected="$1" actual
	: >"$TEST_COMMAND_LOG"
	__dotfiles_prompt
	actual=${PS1@P}
	[[ "$actual" == *"$expected"* ]] || exit 1
	[[ "$(<"$TEST_COMMAND_LOG")" == 0:status ]] || exit 1
}
cd "$HOME"
__dotfiles_prompt
[[ "${PS1@P}" != *'('* ]] || exit 1
cd "$TEST_REPO"
/usr/bin/git init -qb main
render '(main)'
printf x >tracked
render '(main ?)'
/usr/bin/git add tracked
render '(main ✚)'
/usr/bin/git -c user.name=Fixture -c user.email=test@example.invalid commit -qm seed
render '(main)'
/usr/bin/git mv tracked 'moved file'
render '(main ✚)'
/usr/bin/git mv 'moved file' tracked
printf y >>tracked
render '(main ✱)'
/usr/bin/git add tracked
printf z >>tracked
touch $'odd\n# branch.head wrong\tname'
render '(main ✚✱?)'
/usr/bin/git checkout -q --detach
oid=$(/usr/bin/git rev-parse HEAD)
render "(${oid:0:7} ✚✱?)"
/usr/bin/git checkout -qb 'demo$(>executed)'
render '(demo$(>executed) ✚✱?)'
shopt -u promptvars
render '(demo$(>executed) ✚✱?)'
shopt -s promptvars
[[ ! -e executed ]] || exit 1
(exit 42) || __dotfiles_prompt_command
[[ "${PS1@P}" == *'✗42'* ]] || exit 1
git() {
	printf '0:status\n' >>"$TEST_COMMAND_LOG"
	printf '# branch.head main\nu UU N... conflict\n'
}
render '(main ✚✱)'
git() { printf '# branch.head incomplete\n'; return 1; }
__dotfiles_prompt
[[ "${PS1@P}" != *incomplete* ]] || exit 1
BASH
	TEST_BASHRC="$REPO_DIR/bash/.bashrc" TEST_REPO="$repo" HISTFILE=/dev/null \
		PATH=/usr/bin:/bin GIT_CONFIG_NOSYSTEM=1 timeout 10 bash --noprofile --norc -i "$script" </dev/null 2>/dev/null
)

test_alert_uses_only_status_and_label() (
	DOTFILES_DIR="$REPO_DIR"
	# shellcheck disable=SC2262  # Simulate reloading over the previous alias.
	alias alert='echo obsolete'
	source "$REPO_DIR/bash/.bash_aliases"
	! alias alert >/dev/null 2>&1 || return 1
	local calls="$TEST_HARNESS_ROOT/notifications" status
	history() { printf 'unrelated private command\n'; }
	notify-send() { printf '%s\n' "$@" >"$calls"; }
	true
	alert || return 1
	[[ "$(<"$calls")" == $'--urgency=low\n-i\nterminal\n--\nCommand finished (exit 0)' ]] || return 1
	(exit 23) || alert 'Build check' || status=$?
	[[ "${status:-}" == 23 ]] || return 1
	[[ "$(<"$calls")" == $'--urgency=low\n-i\nerror\n--\nBuild check (exit 23)' ]] || return 1
	true
	alert $'--test\nlabel' || return 1
	[[ "$(<"$calls")" == $'--urgency=low\n-i\nterminal\n--\n--test label (exit 0)' ]] || return 1
	notify-send() { return 1; }
	true
	alert 'Offline' 2>"$calls" || return 1
	[[ "$(<"$calls")" == 'Offline (exit 0)' ]]
)

check 'one read-only Git status preserves prompt states and treats names literally' test_prompt_git_states
check 'alert preserves status and sends only an explicit label and exit code' test_alert_uses_only_status_and_label
check 'update-all calls dotfiles update' test_update_all_calls_supported_command
check 'update-codex routes through the guarded Dotfiles update workflow' test_update_codex_routes_through_dotfiles_update
check 'update-copilot alias is absent' test_update_copilot_alias_is_absent
check '.bashrc registers the Dotfiles prompt hook only once' test_bashrc_registers_prompt_hook_once
check '.bashrc turns off Boost flag fetching for every shell' test_bashrc_turns_off_boost_flag_fetching_for_every_shell
check 'Codex shortcuts use exact safe and automatic-approval argv contracts' test_codex_shortcuts_use_exact_approval_contracts
check 'action log retains only the newest logs and clears orphaned captures' test_action_log_retains_only_the_newest_logs

test_cloud_prompt() (
	local script="$TEST_HARNESS_ROOT/cloud.sh"
	cat >"$HOME/kubectl" <<'BASH'
#!/bin/bash
echo call >>"$HOME/calls"
[[ "$1 $2 $3 $4" == 'config view --minify -o' && "$5" == 'jsonpath={.current-context}{"\t"}{.contexts[0].context.namespace}' ]] || exit 2
cat "$HOME/result"
BASH
	chmod +x "$HOME/kubectl"
	cat >"$script" <<'BASH'
source "$TEST_BASHRC"
cd "$HOME" || exit 1
export PATH="$HOME:/usr/bin:/bin"
AWS_PROFILE=product
DOTFILES_AZURE_LABEL=lab
__dotfiles_prompt
[[ "${PS1@P}" != *product* && ! -e calls ]] || exit 1
printf 'demo\tteam-PROD' >result
cloud-prompt on || exit 1
(exit 23) || __dotfiles_prompt
[[ "${PS1@P}" == *'!PROD'*'aws-profile=product az-label=lab k8s-snapshot=demo/team-PROD'*'✗23'* ]] || exit 1
printf 'dev\t' >result
cloud-prompt refresh || exit 1
__dotfiles_prompt
[[ "${PS1@P}" != *'demo/'* ]] || exit 1
[[ "${PS1@P}" == *'k8s-snapshot=dev/default'* && "${PS1@P}" != *'!PROD'* ]] || exit 1
AWS_PROFILE=prd-team
__dotfiles_prompt
[[ "${PS1@P}" == *'!PROD'*'aws-profile=prd-team'* && "$(<calls)" == $'call\ncall' ]] || exit 1
AWS_PROFILE='$(>executed)'
DOTFILES_AZURE_LABEL=$'bad\e[2J'
printf "partial" >result
cloud-prompt refresh || exit 1
__dotfiles_prompt
[[ "${PS1@P}" == *'aws-profile=? az-label=? k8s-snapshot=?'* && ! -e executed ]] || exit 1
unset AWS_PROFILE
AWS_DEFAULT_PROFILE=staging
DOTFILES_AZURE_LABEL=Production-east
__dotfiles_prompt
[[ "${PS1@P}" == *"!PROD"*"aws-profile=staging az-label=Production-east"* ]] || exit 1
cloud-prompt off || exit 1
__dotfiles_prompt
[[ "${PS1@P}" != *'k8s-snapshot'* ]] || exit 1
BASH
	env -i HOME="$HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" TEST_BASHRC="$REPO_DIR/bash/.bashrc" HISTFILE=/dev/null \
		PATH=/usr/bin:/bin timeout 10 bash --noprofile --norc -i "$script" </dev/null 2>/dev/null
)

check 'cloud hints are opt-in, literal and refreshed without per-prompt kubectl calls' test_cloud_prompt

test_gitlab_token_stays_out_of_shell() (
	local config="$XDG_CONFIG_HOME/agentbot" script="$TEST_HARNESS_ROOT/credentials.sh"
	mkdir -p "$config"
	chmod 700 "$config"
	printf 'GITLAB_MCP_READ_TOKEN=saved-fixture\n' >"$config/gitlab.env"
	printf 'GITHUB_TOKEN=github-fixture\n' >"$config/github.env"
	chmod 600 "$config/gitlab.env" "$config/github.env"
	cat >"$script" <<'BASH'
source "$TEST_BASHRC"
[[ ! -v GITLAB_MCP_READ_TOKEN && $GITHUB_MCP_TOKEN == github-fixture ]] || exit 1
export GITLAB_MCP_READ_TOKEN=explicit-fixture
source "$TEST_BASHRC"
[[ $GITLAB_MCP_READ_TOKEN == explicit-fixture ]] || exit 1
BASH
	env -i HOME="$HOME" XDG_CONFIG_HOME="$XDG_CONFIG_HOME" TEST_BASHRC="$REPO_DIR/bash/.bashrc" HISTFILE=/dev/null \
		PATH=/usr/bin:/bin timeout 10 bash --noprofile --norc -i "$script" </dev/null 2>/dev/null
)

check 'Bash leaves saved GitLab credentials to Agentbot and preserves explicit overrides and GitHub' test_gitlab_token_stays_out_of_shell

test_harness_cleanup
finish_tests
