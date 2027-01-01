#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2016,SC2317  # Loader paths, child-shell code and indirect tests.
# The Bash resolver against every state a shared checkout can be in.
#
# agentbot/tests/test_shared_paths.py covers the Python resolver. Agentbot
# carries this same Bash file apart from its required revision.
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$TEST_DIR/.." && pwd)"
# shellcheck source=tests/lib/harness.sh
source "$TEST_DIR/lib/harness.sh"
test_harness_init
test_harness_report_init

RESOLVER="$ROOT/scripts/lib/shared_resolve.sh"
REQUIRED="$(sed -n 's/^DOTFILES_SHARED_CONTRACT_REQUIRED=\([0-9]*\)$/\1/p' "$RESOLVER")"

# make_shared <parent> [contract]: without a contract the file is absent.
make_shared() {
	mkdir -p -- "$1/dotfiles-shared/scripts/lib/shared/tui"
	: >"$1/dotfiles-shared/scripts/lib/shared/tui/colors.sh"
	[[ $# -lt 2 ]] || printf '%s\n' "$2" >"$1/dotfiles-shared/CONTRACT"
}

# Resolve for <parent>/dotfiles in a clean shell and print the root it chose.
resolve_from() {
	env -i PATH=/usr/bin:/bin HOME="$TEST_HARNESS_ROOT/empty-home" "$BASH" -c '
		set -euo pipefail
		source "$1"
		dotfiles_shared_resolve "$2"
		printf "%s\n" "$DOTFILES_SHARED_ROOT"
	' _ "$RESOLVER" "$1/dotfiles"
}

test_matching_and_newer_contracts_resolve() (
	local contract parent
	for contract in "$REQUIRED" "$((REQUIRED + 1))" "$((REQUIRED + 10))"; do
		parent="$TEST_HARNESS_ROOT/parent with spaces $contract"
		make_shared "$parent" "$contract"
		[[ "$(resolve_from "$parent")" == "$parent/dotfiles-shared" ]] || return 1
	done
)

test_older_contract_names_both_revisions_and_the_pull() (
	local parent="$TEST_HARNESS_ROOT/older" message
	make_shared "$parent" "$((REQUIRED - 1))"
	! message="$(resolve_from "$parent" 2>&1)" || return 1
	[[ "$message" == *"CONTRACT $((REQUIRED - 1)), older than the $REQUIRED"* &&
		"$message" == *"git -C $parent/dotfiles-shared pull"* ]]
)

test_malformed_contracts_are_refused() (
	local contract parent message index=0
	for contract in '' five -1 5.0 '6; true' '$(true)'; do
		index=$((index + 1))
		parent="$TEST_HARNESS_ROOT/malformed-$index"
		make_shared "$parent" "$contract"
		! message="$(resolve_from "$parent" 2>&1)" || return 1
		[[ "$message" == *'unreadable CONTRACT'* ]] || return 1
	done
)

test_missing_contract_or_checkout_names_the_clone() (
	local parent message
	make_shared "$TEST_HARNESS_ROOT/no-contract"
	mkdir -p -- "$TEST_HARNESS_ROOT/no-checkout"
	for parent in "$TEST_HARNESS_ROOT/no-contract" "$TEST_HARNESS_ROOT/no-checkout"; do
		! message="$(resolve_from "$parent" 2>&1)" || return 1
		[[ "$message" == *'no dotfiles-shared checkout found'* && "$message" == *'git clone '* ]] || return 1
	done
)

check 'matching and newer contracts resolve, with spaces in the path' test_matching_and_newer_contracts_resolve
check 'an older contract names both revisions and the pull' test_older_contract_names_both_revisions_and_the_pull
check 'malformed contracts are refused' test_malformed_contracts_are_refused
check 'a missing contract or checkout names the clone' test_missing_contract_or_checkout_names_the_clone

finish_tests
