#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$TEST_DIR/.." && pwd)"
# shellcheck source=tests/lib/harness.sh
source "$TEST_DIR/lib/harness.sh"
test_harness_init
test_harness_report_init

PATH="$TEST_FAKE_BIN:/usr/bin:/bin"

source "$ROOT/scripts/lib/installers/logging.sh"
# shellcheck source=scripts/lib/installers/activation.sh
source "$ROOT/scripts/lib/installers/activation.sh"
# shellcheck source=scripts/lib/installers/terraform_mcp.sh
source "$ROOT/scripts/lib/installers/terraform_mcp.sh"

uname() {
	case "$1" in
	-s) printf 'Linux\n' ;;
	-m) printf 'x86_64\n' ;;
	*) command uname "$@" ;;
	esac
}

skip_unless_forced() { [[ "${DOTFILES_FORCE:-0}" != 1 ]] && log_skip "$1"; }

SERVE="$TEST_HARNESS_ROOT/serve"
KEYS="$TEST_HARNESS_ROOT/keys"

# make_key <name>: a signing key in its own home; prints its fingerprint.
make_key() {
	local home="$KEYS/$1"
	mkdir -p "$KEYS"
	mkdir -m 700 "$home"
	GNUPGHOME="$home" gpg --batch --quiet --passphrase '' --quick-gen-key "$1 <$1@example.test>" ed25519 sign never 2>/dev/null
	GNUPGHOME="$home" gpg --batch --with-colons --fingerprint 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }'
}

# release <version> <signing key> [digest]: the zip, SHA256SUMS, signature and
# public key the fake curl serves.
release() {
	local version="$1" signer="$2" digest="${3:-}" dir zip sums
	rm -rf -- "$SERVE"
	mkdir -p "$SERVE"
	dir="$TEST_HARNESS_ROOT/build"
	rm -rf -- "$dir"
	mkdir -p "$dir"
	printf '%s\n' '#!/usr/bin/env bash' "printf 'Terraform MCP Server\\nVersion: %s\\n' '$version'" >"$dir/terraform-mcp-server"
	chmod +x "$dir/terraform-mcp-server"
	zip="$SERVE/terraform-mcp-server_${version}_linux_amd64.zip"
	(cd "$dir" && python3 -c 'import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.write("terraform-mcp-server")' "$zip")
	[[ -n "$digest" ]] || digest="$(sha256sum "$zip" | awk '{print $1}')"
	sums="$SERVE/terraform-mcp-server_${version}_SHA256SUMS"
	printf '%s  %s\n' "$digest" "${zip##*/}" >"$sums"
	GNUPGHOME="$KEYS/$signer" gpg --batch --quiet --detach-sign -o "$sums.72D7468F.sig" "$sums" 2>/dev/null
	# The served public key always belongs to the "hashicorp" key; a wrong
	# signer is a release signed by some other key.
	GNUPGHOME="$KEYS/hashicorp" gpg --batch --armor --export >"$SERVE/pgp-key.txt" 2>/dev/null
	GNUPGHOME="$KEYS/$signer" gpg --batch --armor --export >>"$SERVE/pgp-key.txt" 2>/dev/null
	printf '{"version": "%s"}\n' "$version" >"$SERVE/latest"
}

curl() {
	local out='' url="${*: -1}" previous=''
	for argument in "$@"; do
		[[ "$previous" == -o ]] && out="$argument"
		previous="$argument"
	done
	local file="$SERVE/${url##*/}"
	[[ -f "$file" ]] || return 22
	if [[ -n "$out" ]]; then cp -- "$file" "$out"; else cat -- "$file"; fi
}

reset_home() { rm -rf -- "$HOME/.local"; }

TERRAFORM_MCP_KEY_FINGERPRINT="$(make_key hashicorp)"
make_key intruder >/dev/null

test_fresh_install_verifies_the_signature_and_stamps_ownership() (
	reset_home
	release 1.4.1 hashicorp
	install_terraform_mcp >/dev/null || return 1
	[[ "$(terraform_mcp_installed_tag)" == v1.4.1 ]] || return 1
	[[ "$(<"$HOME/.local/share/dotfiles/terraform_mcp.version")" == v1.4.1 ]] || return 1
	terraform_mcp_is_dotfiles_owned
)

test_a_release_signed_by_another_key_installs_nothing() (
	reset_home
	release 1.4.1 intruder
	! install_terraform_mcp >/dev/null 2>&1 || return 1
	[[ ! -e "$HOME/.local/bin/terraform-mcp-server" ]]
)

test_a_checksum_mismatch_installs_nothing() (
	reset_home
	release 1.4.1 hashicorp "$(printf '0%.0s' {1..64})"
	! install_terraform_mcp >/dev/null 2>&1 || return 1
	[[ ! -e "$HOME/.local/bin/terraform-mcp-server" ]]
)

test_update_advances_an_owned_binary_and_check_reports_it() (
	reset_home
	release 1.4.1 hashicorp
	install_terraform_mcp >/dev/null || return 1
	release 1.5.0 hashicorp
	[[ "$(check_terraform_mcp)" == 'Terraform MCP server|v1.4.1|v1.5.0|upgrade' ]] || return 1
	upgrade_terraform_mcp >/dev/null || return 1
	[[ "$(terraform_mcp_installed_tag)" == v1.5.0 ]] || return 1
	! check_terraform_mcp >/dev/null
)

test_an_external_binary_is_preserved() (
	reset_home
	mkdir -p "$TEST_FAKE_BIN"
	printf '%s\n' '#!/usr/bin/env bash' "printf 'Terraform MCP Server\\nVersion: 0.9.0\\n'" >"$TEST_FAKE_BIN/terraform-mcp-server"
	chmod +x "$TEST_FAKE_BIN/terraform-mcp-server"
	release 1.4.1 hashicorp
	DOTFILES_FORCE=1 install_terraform_mcp >/dev/null 2>&1 || return 1
	[[ ! -e "$HOME/.local/bin/terraform-mcp-server" ]] || return 1
	local report
	report="$(check_terraform_mcp || true)"
	rm -f -- "$TEST_FAKE_BIN/terraform-mcp-server"
	[[ "$report" == 'Terraform MCP server|v0.9.0|—|external' ]]
)

if command -v gpg >/dev/null 2>&1; then
	expect_success 'a fresh install verifies the signature and stamps ownership' test_fresh_install_verifies_the_signature_and_stamps_ownership
	expect_success 'a release signed by another key installs nothing' test_a_release_signed_by_another_key_installs_nothing
	expect_success 'a checksum mismatch installs nothing' test_a_checksum_mismatch_installs_nothing
	expect_success 'update advances an owned binary and check reports it' test_update_advances_an_owned_binary_and_check_reports_it
	expect_success 'an external binary is preserved, forced or not' test_an_external_binary_is_preserved
fi

finish_tests
