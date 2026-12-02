#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2317
set -euo pipefail
TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd -- "$TEST_DIR/.." && pwd)"
source "$TEST_DIR/lib/harness.sh"
test_harness_init
test_harness_report_init
source "$TEST_DIR/lib/dotfiles_env.sh"
NOT_INSTALLED='not installed'

lazy_fixture() {
	export HOME="$TEST_HARNESS_ROOT/$1-$2"
	mkdir -p "$HOME/.local/bin" "$HOME/external" "$HOME/payload"
	export PATH="$HOME/.local/bin:/usr/bin:/bin"
	printf '#!/bin/sh\necho "version=1.0.0"\n' >"$HOME/.local/bin/$1"
	chmod +x "$HOME/.local/bin/$1"
	log_step() { :; }
	log_ok() { :; }
	log_warn() { :; }
	log_skip() { :; }
	github_latest_release_version() { echo 2.0.0; }
	_github_latest_version() { echo 2.0.0; }
	_linux_github_arch_suffix() { echo x86_64; }
	printf '#!/bin/sh\necho "version=2.0.0"\n' >"$HOME/payload/$1"
	chmod +x "$HOME/payload/$1"
	local platform=Linux
	[[ "$1" == lazygit ]] && platform=linux
	local asset="${1}_2.0.0_${platform}_x86_64.tar.gz"
	tar -czf "$HOME/$asset" -C "$HOME/payload" "$1"
	(cd "$HOME" && sha256sum "$asset" >checksums.txt)
	github_curl() {
		echo downloaded >"$HOME/downloaded"
		cp "$HOME/${4##*/}" "$3"
	}
	sudo() {
		echo privileged >>"$HOME/privileged"
		return 99
	}
}

lazy_owned() {
	mkdir -p "$HOME/.local/share/dotfiles"
	printf 'v1.0.0|%s\n' "$(sha256sum "$HOME/.local/bin/$1" | cut -d' ' -f1)" >"$HOME/.local/share/dotfiles/$1.receipt"
}

test_lazy_refuses_external() (
	local tool="$1" mode="$2" rc=0
	lazy_fixture "$tool" "$mode"
	case "$mode" in
	bin-parent)
		lazy_owned "$tool"
		mv "$HOME/.local/bin" "$HOME/managed-bin"
		ln -s "$HOME/managed-bin" "$HOME/.local/bin"
		;;
	receipt-parent)
		lazy_owned "$tool"
		mv "$HOME/.local/share/dotfiles" "$HOME/receipts"
		ln -s "$HOME/receipts" "$HOME/.local/share/dotfiles"
		;;
	binary-link)
		lazy_owned "$tool"
		mv "$HOME/.local/bin/$tool" "$HOME/external/$tool"
		ln -s "$HOME/external/$tool" "$HOME/.local/bin/$tool"
		;;
	bad-receipt)
		lazy_owned "$tool"
		printf 'v1.0.0|%064d\n' 0 >"$HOME/.local/share/dotfiles/$tool.receipt"
		;;
	shadow)
		lazy_owned "$tool"
		cp "$HOME/.local/bin/$tool" "$HOME/external/$tool"
		PATH="$HOME/external:$PATH"
		;;
	tamper)
		lazy_owned "$tool"
		echo '# tampered' >>"$HOME/.local/bin/$tool"
		;;
	receipt-link)
		lazy_owned "$tool"
		mv "$HOME/.local/share/dotfiles/$tool.receipt" "$HOME/receipt"
		ln -s "$HOME/receipt" "$HOME/.local/share/dotfiles/$tool.receipt"
		;;
	external)
		mv "$HOME/.local/bin/$tool" "$HOME/external/$tool"
		PATH="$HOME/external:$PATH"
		;;
	esac
	local before
	before="$(sha256sum "$(command -v "$tool")")"
	"install_${tool}_from_github" >/dev/null 2>&1 || rc=$?
	[[ "$rc" -ne 0 && ! -e "$HOME/privileged" && ! -e "$HOME/downloaded" ]] || return 1
	[[ "$(sha256sum "$(command -v "$tool")")" == "$before" ]] || return 1
	local row
	row="$("check_$tool" || true)"
	[[ "$row" == *'|external' ]] || return 1
	[[ "$("_comp_probe_$tool")" == *'(external)' ]]
)

test_lazy_refuses_legacy_system_path() (
	local tool="$1" rc=0
	lazy_fixture "$tool" legacy
	rm "$HOME/.local/bin/$tool"
	command() {
		if [[ "$*" == "-v $tool" ]]; then printf '/usr/local/bin/%s\n' "$tool"; else builtin command "$@"; fi
	}
	github_curl() {
		echo downloaded >"$HOME/downloaded"
		return 1
	}
	"install_${tool}_from_github" >/dev/null 2>&1 || rc=$?
	[[ "$rc" -ne 0 && ! -e "$HOME/downloaded" && ! -e "$HOME/privileged" ]]
)

test_lazy_fresh_install() (
	local tool="$1"
	lazy_fixture "$tool" fresh
	rm "$HOME/.local/bin/$tool"
	# The fixture excludes /usr/local/bin, where a real legacy installation may live.
	"install_${tool}_from_github" >/dev/null 2>&1 || return 1
	[[ "$("$HOME/.local/bin/$tool" --version)" == version=2.0.0 ]] || return 1
	lazy_cli_is_dotfiles_owned "$tool"
)

test_lazy_owned_update() (
	local tool="$1"
	lazy_fixture "$tool" owned
	lazy_owned "$tool"
	"upgrade_$tool" >/dev/null 2>&1 || return 1
	[[ "$("$HOME/.local/bin/$tool" --version)" == version=2.0.0 ]] || return 1
	lazy_cli_is_dotfiles_owned "$tool" || return 1
	[[ "$(cat "$HOME/.local/share/dotfiles/$tool.receipt")" == v2.0.0\|* ]]
)

test_lazy_failed_update_preserves() (
	local tool="$1" failure="$2" rc=0 before receipt
	lazy_fixture "$tool" "$failure"
	lazy_owned "$tool"
	before="$(sha256sum "$HOME/.local/bin/$tool")"
	receipt="$(cat "$HOME/.local/share/dotfiles/$tool.receipt")"
	case "$failure" in
	download) github_curl() {
		touch "$HOME/failure-reached"
		return 1
	} ;;
	version)
		printf '#!/bin/sh\ntouch "$HOME/failure-reached"\necho 9.9.9\n' >"$HOME/payload/$tool"
		local asset
		asset="$(find "$HOME" -maxdepth 1 -name '*.tar.gz')"
		tar -czf "$asset" -C "$HOME/payload" "$tool"
		(cd "$HOME" && sha256sum "${asset##*/}" >checksums.txt)
		;;
	stamp) mv() {
		if [[ "$*" == *'.receipt.'* ]]; then
			touch "$HOME/failure-reached"
			return 1
		fi
		command mv "$@"
	} ;;
	esac
	"upgrade_$tool" >/dev/null 2>&1 || rc=$?
	[[ "$rc" -ne 0 && -e "$HOME/failure-reached" && "$(sha256sum "$HOME/.local/bin/$tool")" == "$before" ]] || return 1
	[[ "$(cat "$HOME/.local/share/dotfiles/$tool.receipt")" == "$receipt" ]]
)

test_lazy_unknown() (
	local tool="$1" mode="$2" rc=0 row
	lazy_fixture "$tool" "unknown-$mode"
	lazy_owned "$tool"
	_github_latest_version() {
		[[ "$mode" != partial ]] || echo 2.0.0
		return 1
	}
	row="$("check_$tool" || true)"
	[[ "$row" == *'|unknown' ]] || return 1
	"upgrade_$tool" >/dev/null 2>&1 || rc=$?
	[[ "$rc" -ne 0 && "$("$HOME/.local/bin/$tool" --version)" == version=1.0.0 ]]
)

test_release_digest_uses_pinned_endpoint() (
	local url_log="$TEST_HARNESS_ROOT/pinned-url" digest
	github_curl() {
		local output='' url='' arg
		while (($#)); do
			arg="$1"
			shift
			if [[ "$arg" == -o ]]; then
				output="$1"
				shift
			fi
			[[ "$arg" != https://* ]] || url="$arg"
		done
		printf '%s\n' "$url" >"$url_log"
		printf '{"tag_name":"v7.6.0","assets":[{"name":"selected.deb","digest":"sha256:%064d"}]}' 0 >"$output"
	}
	digest="$(github_release_asset_sha256 PowerShell/PowerShell selected.deb v7.6.0)" || return 1
	[[ "$digest" == "$(printf '%064d' 0)" ]] || return 1
	[[ "$(cat "$url_log")" == 'https://api.github.com/repos/PowerShell/PowerShell/releases/tags/v7.6.0' ]]
)

test_powershell_digest() (
	local mode="$1" rc=0
	export HOME="$TEST_HARNESS_ROOT/powershell-$mode"
	mkdir -p "$HOME"
	github_latest_release_version() { echo 7.6.0; }
	uname() { echo x86_64; }
	github_api_release_json() {
		[[ "$2" == v7.6.0 ]] || return 1
		local digest
		digest="$(printf package | sha256sum | cut -d' ' -f1)"
		case "$mode" in missing)
			echo '{"tag_name":"v7.6.0","assets":[] }'
			return
			;;
		mismatch) digest="$(printf wrong | sha256sum | cut -d' ' -f1)" ;; malformed) digest=xyz ;; wrong-tag)
			echo '{"tag_name":"v7.7.0","assets":[]}'
			return
			;;
		esac
		printf '{"tag_name":"v7.6.0","assets":[{"name":"powershell_7.6.0-1.deb_amd64.deb","digest":"sha256:%s"}]}' "$digest"
	}
	github_curl() {
		[[ "$4" == 'https://github.com/PowerShell/PowerShell/releases/download/v7.6.0/powershell_7.6.0-1.deb_amd64.deb' ]] || return 1
		printf package >"$3"
	}
	sudo() {
		[[ "$*" == apt-get* ]] || return 1
		echo installed >"$HOME/apt"
	}
	install_powershell_from_github >/dev/null 2>&1 || rc=$?
	if [[ "$mode" == valid ]]; then [[ "$rc" == 0 && -f "$HOME/apt" ]]; else [[ "$rc" -ne 0 && ! -e "$HOME/apt" ]]; fi
)

for tool in lazygit lazydocker; do
	for mode in unreceipted external shadow tamper receipt-link bad-receipt binary-link bin-parent receipt-parent; do
		check "$tool refuses $mode binaries and reports external" test_lazy_refuses_external "$tool" "$mode"
	done
	check "$tool refuses unreceipted /usr/local/bin before download or privilege" test_lazy_refuses_legacy_system_path "$tool"
	check "$tool fresh install creates a checksum receipt" test_lazy_fresh_install "$tool"
	check "$tool refreshes owned binary and checksum receipt" test_lazy_owned_update "$tool"
	for failure in download version stamp; do
		check "$tool preserves binary and receipt on $failure failure" test_lazy_failed_update_preserves "$tool" "$failure"
	done
	for mode in empty partial; do
		check "$tool failed $mode metadata stays unknown on check and apply" test_lazy_unknown "$tool" "$mode"
	done
done
check 'release digest fetches the exact selected tag endpoint' test_release_digest_uses_pinned_endpoint
for mode in valid missing mismatch malformed wrong-tag; do
	check "PowerShell exact release digest: $mode" test_powershell_digest "$mode"
done
test_harness_cleanup
finish_tests
