#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$TEST_DIR/.." && pwd)"
source "$TEST_DIR/lib/harness.sh"
test_harness_init
test_harness_report_init
source "$ROOT/scripts/lib/installers/logging.sh"
source "$ROOT/scripts/lib/installers/cli_tools.sh"
source "$ROOT/scripts/lib/updates/common.sh"
source "$ROOT/scripts/lib/updates/runtimes.sh"
export NVM_DIR="$HOME/.nvm"

_run_quiet_command() {
	shift
	"$@"
}
skip_unless_forced() { return 0; }
node() { echo v20.0.0; }
mkdir -p "$NVM_DIR/alias"
cat >"$NVM_DIR/nvm.sh" <<'EOF'
# Keep installed versions and aliases across processes, unlike the active version.
nvm() {
 printf '%s\n' "$*" >>"$TEST_URL_LOG"
 local version
 case "$1" in
 version-remote|install)
  echo v26.15.1 >"$NVM_DIR/latest"
  if [[ "$1" == version-remote ]]; then echo v26.15.1; return; fi
  [[ "${NVM_FAIL_INSTALL:-0}" == 0 ]] || return 17
  touch "$NVM_DIR/v26.15.1"
  nvm use --silent v26.15.1 ;;
 version)
  case "$2" in
   default) version=$(cat "$NVM_DIR/alias/default") || return 1 ;;
   --only=lts) version=v26.15.0 ;;
   *) version=$2 ;;
  esac
  if [[ "$version" == 'lts/*' ]]; then version=$(cat "$NVM_DIR/latest"); fi
  [[ -f "$NVM_DIR/$version" ]] || return 1
  echo "$version" ;;
 use)
  active=${!#}
  node() { echo "$active"; }
  npm() { echo 12.2.3; }
  npx() { [[ "$active" != "${BROKEN_NPX:-}" ]] && echo 12.2.3; } ;;
 alias) echo "$4" >"$NVM_DIR/alias/default" ;;
 current) echo "$active" ;;
 *) return 1 ;;
 esac
}
EOF

test_fresh_install_follows_the_same_lts_channel_as_updates() (
	: >"$TEST_URL_LOG"
	install_node_via_nvm >/dev/null || return 1
	grep -Fxq 'install --lts' "$TEST_URL_LOG" || return 1
	grep -Fxq 'alias --no-colors default v26.15.1' "$TEST_URL_LOG"
)

test_failed_install_does_not_change_the_default_alias() (
	: >"$TEST_URL_LOG"
	local status=0
	export NVM_FAIL_INSTALL=1
	install_node_via_nvm >/dev/null 2>&1 || status=$?
	[[ "$status" == 17 ]] || return 1
	! grep -q '^alias ' "$TEST_URL_LOG"
)

test_existing_acceptable_node_is_preserved_without_manager_calls() (
	: >"$TEST_URL_LOG"
	node() { echo v26.14.0; }
	install_node_via_nvm >/dev/null || return 1
	[[ ! -s "$TEST_URL_LOG" ]]
)

legacy_default() {
	echo 'lts/*' >"$NVM_DIR/alias/default"
	echo "$1" >"$NVM_DIR/latest"
	touch "$NVM_DIR/v26.15.0"
	rm -f "$NVM_DIR/v26.15.1"
}

test_remote_check_and_two_updates() (
	legacy_default v26.15.0
	[[ "$(node_lts_version)" == 26.15.1 ]] || return 1
	[[ "$(<"$NVM_DIR/latest")" == v26.15.0 ]] || return 1
	(upgrade_node >/dev/null) || return 1
	[[ "$(<"$NVM_DIR/alias/default")" == v26.15.1 ]] || return 1
	upgrade_node >/dev/null || return 1
	[[ "$(node --version)" == v26.15.1 && "$(npm --version)" == 12.2.3 ]]
)

test_recover_stale_default() (
	legacy_default v26.15.1
	_load_nvm
	[[ "$(check_node || :)" == *'|refresh-required' ]] || return 1
	upgrade_node >/dev/null || return 1
	[[ "$UPGRADE_STEP_ACTIVE_RESULT" == recovered ]] || return 1
	[[ "$(<"$NVM_DIR/alias/default")" == v26.15.1 && "$(node --version)" == v26.15.1 ]]
)

test_keep_working_default() (
	local failure=$1
	legacy_default v26.15.1
	if [[ "$failure" == install ]]; then NVM_FAIL_INSTALL=1; else BROKEN_NPX=v26.15.1; fi
	if upgrade_node >/dev/null 2>&1; then return 1; fi
	[[ "$(<"$NVM_DIR/alias/default")" == v26.15.0 && "$(node --version)" == v26.15.0 ]] || return 1
	npx --version >/dev/null
)

expect_success 'fresh Node install and updates select the LTS channel' test_fresh_install_follows_the_same_lts_channel_as_updates
expect_success 'failed Node installation preserves the default alias' test_failed_install_does_not_change_the_default_alias
expect_success 'normal setup preserves an existing acceptable Node' test_existing_acceptable_node_is_preserved_without_manager_calls
expect_success 'LTS discovery leaves the alias intact across two updates' test_remote_check_and_two_updates
expect_success 'a missing moving target recovers from the installed LTS' test_recover_stale_default
expect_success 'a failed download keeps the working Node' test_keep_working_default install
expect_success 'a broken npx keeps the working Node' test_keep_working_default npx
finish_tests
