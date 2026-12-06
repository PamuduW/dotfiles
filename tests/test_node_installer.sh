#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$TEST_DIR/.." && pwd)"
source "$TEST_DIR/lib/harness.sh"
test_harness_init
test_harness_report_init
source "$ROOT/scripts/lib/installers/logging.sh"
source "$ROOT/scripts/lib/installers/cli_tools.sh"

_run_quiet_command() {
	shift
	"$@"
}
skip_unless_forced() { return 0; }
node() { echo v20.0.0; }
mkdir -p "$HOME/.nvm"
cat >"$HOME/.nvm/nvm.sh" <<'EOF'
nvm() {
 printf '%s\n' "$*" >>"$TEST_URL_LOG"
 if [[ "$1" == install ]]; then
  [[ "${NVM_FAIL_INSTALL:-0}" == 0 ]] || return 17
  node() { echo v26.14.0; }
 fi
}
EOF

test_fresh_install_follows_the_same_lts_channel_as_updates() (
	: >"$TEST_URL_LOG"
	install_node_via_nvm >/dev/null || return 1
	grep -Fxq 'install --lts' "$TEST_URL_LOG" || return 1
	grep -Fxq 'alias --no-colors default lts/*' "$TEST_URL_LOG"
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

expect_success 'fresh Node install and updates select the LTS channel' test_fresh_install_follows_the_same_lts_channel_as_updates
expect_success 'failed Node installation preserves the default alias' test_failed_install_does_not_change_the_default_alias
expect_success 'normal setup preserves an existing acceptable Node' test_existing_acceptable_node_is_preserved_without_manager_calls
finish_tests
