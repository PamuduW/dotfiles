#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$TEST_DIR/.." && pwd)"
source "$TEST_DIR/lib/harness.sh"
test_harness_init
test_harness_report_init
source "$ROOT/scripts/lib/updates/common.sh"
source "$ROOT/scripts/lib/tool_resolve.sh"
source "$ROOT/scripts/lib/installers/logging.sh"
source "$ROOT/scripts/lib/installers/github_release.sh"
source "$ROOT/scripts/lib/components/load.sh"
source "$ROOT/scripts/lib/full_update.sh"
source "$ROOT/scripts/lib/updates/github_cli.sh"

NOT_INSTALLED='not installed'
log_step() { :; }
log_skip() { :; }
github_latest_release_version() { _github_latest_version "$@"; }
log_warn() { :; }
log_ok() { :; }
_linux_github_arch_suffix() { echo x86_64; }
_github_latest_version() {
	echo query >>"$log"
	echo "${latest:-2.108.0}"
}
github_release_asset_sha256() {
	[[ "$*" == 'cli/cli gh_2.108.0_linux_amd64.tar.gz v2.108.0' ]] || return 1
	sha256sum "$archive" | cut -d' ' -f1
}
github_curl() {
	[[ "${!#}" == https://github.com/cli/cli/releases/download/v2.108.0/gh_2.108.0_linux_amd64.tar.gz ]] || return 1
	while [[ "$1" != -o ]]; do shift; done
	cp "$archive" "$2"
	if [[ "${corrupt:-}" ]]; then echo corrupt >>"$2"; fi
}

fixture() {
	HOME="$(mktemp -d "$TEST_HARNESS_ROOT/gh.XXXXXX")"
	export HOME PATH="$HOME/.local/bin:$TEST_FAKE_BIN:/usr/bin:/bin"
	local dir=gh_2.108.0_linux_amd64
	bin="$HOME/.local/bin/gh"
	receipt="$HOME/.local/share/vendor-upgrades/gh.json"
	archive="$HOME/release.tgz"
	log="$HOME/events"
	mkdir -p "${bin%/*}" "${receipt%/*}" "$HOME/$dir/bin"
	printf '#!/bin/sh\necho gh version 2.106.1\n' >"$bin"
	chmod +x "$bin"
	printf '#!/bin/sh\necho gh version %s\n' "${1:-2.108.0}" >"$HOME/$dir/bin/gh"
	tar -czf "$archive" -C "$HOME" "$dir"
	jq -n --arg hash "$(sha256sum "$bin" | cut -d' ' -f1)" '{
	  tool:"gh",owner:"manual upstream release; not updated by Dotfiles",
	  version:"2.106.1",source:"https://github.com/cli/cli/releases/tag/v2.106.1",
	  binary_sha256:$hash,asset:"gh_2.106.1_linux_amd64.tar.gz",preserved_apt_binary:"/usr/bin/gh"
	}' >"$receipt"
	chmod 600 "$receipt"
	cp "$receipt" "$HOME/original"
	unset DOTFILES_MANAGE_GH
}

test_fresh_install() (
	fixture
	mv "$bin" "$HOME/old-gh"
	mv "$receipt" "$HOME/old-receipt"
	rmdir "${receipt%/*}" "${bin%/*}"
	[[ "$(comp_probe github_cli)" == missing* ]] || return 1
	is_on github_cli || return 1
	ui_print_plan_row() { echo "$1|$2|$3"; }
	[[ "$(comp_plan_row github_cli)" == "GitHub CLI|"*"|1" ]] || return 1
	[[ "$(comp_dependency github_cli)" == system_packages ]] || return 1
	comp_install github_cli || return 1
	[[ "$(_gh_local_state)" == '2.108.0|dotfiles' ]] || return 1
	[[ "$(comp_probe github_cli)" == 'installed|gh 2.108.0 (Dotfiles managed)' ]] || return 1
	[[ "$(stat -c %a "$receipt")" == 600 ]] || return 1
	: >"$log"
	comp_install github_cli || return 1
	[[ ! -s "$log" ]] || return 1
	DOTFILES_FORCE_REINSTALL=1 comp_install github_cli || return 1
	[[ -s "$log" ]] && cmp "${receipt%/*}"/gh-backup.*/gh "$bin" || return 1
	_full_update_kept_by_update_step github_cli
)

test_fresh_failure() (
	fixture
	mv "$bin" "$HOME/old-gh"
	mv "$receipt" "$HOME/old-receipt"
	corrupt=1
	if comp_install github_cli; then return 1; fi
	[[ ! -e "$bin" && ! -e "$receipt" ]]
)

test_preserve_external() (
	fixture
	mv "$receipt" "$HOME/unmanaged"
	if DOTFILES_FORCE_REINSTALL=1 comp_install github_cli; then return 1; fi
	[[ ! -e "$log" && ! -e "$receipt" ]] && grep -q 2.106.1 "$bin"
)

test_default_update() (
	fixture
	DOTFILES_MANAGE_GH=0 upgrade_github_cli || return 1
	[[ ! -e "$log" ]] || return 1
	[[ "$(check_github_cli || :)" == 'GitHub CLI (local)|2.106.1|2.108.0|upgrade' ]] || return 1
	cmp "$receipt" "$HOME/original" || return 1
	upgrade_github_cli || return 1
	[[ "$UPGRADE_STEP_ACTIVE_RESULT" == updated && "$("$bin" --version)" == 'gh version 2.108.0' ]] || return 1
	[[ "$(stat -c %a "$receipt")" == 600 ]] || return 1
	jq -e '.owner=="dotfiles" and .version=="2.108.0" and .preserved_apt_binary=="/usr/bin/gh"' "$receipt" >/dev/null || return 1
	cmp "${receipt%/*}"/gh-backup.*/gh.json "$HOME/original" || return 1
	grep -q 2.106.1 "${receipt%/*}"/gh-backup.*/gh || return 1
	unset DOTFILES_MANAGE_GH
	upgrade_github_cli || return 1
	[[ "$UPGRADE_STEP_ACTIVE_RESULT" == already-current ]] || return 1
	echo '# edited' >>"$bin"
	if upgrade_github_cli; then return 1; fi
	DOTFILES_MANAGE_GH=0 upgrade_github_cli || return 1
	[[ "$UPGRADE_STEP_ACTIVE_RESULT" == skipped ]]
)

test_missing_receipt() (
	fixture
	mv "$receipt" "$HOME/unmanaged"
	upgrade_github_cli || return 1
	if DOTFILES_MANAGE_GH=1 upgrade_github_cli; then return 1; fi
	[[ ! -e "$log" && ! -e "$receipt" ]] && grep -q 2.106.1 "$bin"
)

test_rejection() (
	fixture "${2:-2.108.0}"
	export DOTFILES_MANAGE_GH=1
	case "$1" in
	corrupt) corrupt=1 ;;
	edited) echo '# changed' >>"$bin" ;;
	link) mv "$bin" "$HOME/other" && ln -s "$HOME/other" "$bin" ;;
	publish) mv() {
		if [[ "${!#}" == "$receipt" ]]; then return 1; fi
		command mv "$@"
	} ;;
	esac
	if upgrade_github_cli; then return 1; fi
	cmp "$receipt" "$HOME/original" && grep -q 2.106.1 "$bin"
)

expect_success 'fresh GitHub CLI selection, install, summary probe, skip and forced reinstall' test_fresh_install
expect_success 'corrupt fresh release leaves no binary or receipt' test_fresh_failure
expect_success 'forced setup preserves an unmanaged GitHub CLI' test_preserve_external
expect_success 'no receipt means no adoption or downloads' test_missing_receipt
expect_success 'verified gh updates by default, supports opt-out and has a read-only preview' test_default_update
expect_success 'modified gh is preserved' test_rejection edited
expect_success 'linked gh is preserved' test_rejection link
expect_success 'archive digest mismatch preserves gh' test_rejection corrupt
expect_success 'wrong gh version is rejected' test_rejection version 2.107.0
expect_success 'receipt publish failure rolls back gh' test_rejection publish
finish_tests
