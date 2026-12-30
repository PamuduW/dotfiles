# shellcheck shell=bash

# HashiCorp's Terraform MCP server, installed to ~/.local/bin for Agentbot's
# terraform_registry MCP entry, which runs it with only the public registry
# toolset.
#
# HashiCorp publishes it on releases.hashicorp.com, not as GitHub release
# assets, so the GitHub digest check the other release tools use does not
# apply. Instead the SHA256SUMS file must carry a valid signature from
# HashiCorp's release key, pinned below by fingerprint, before its checksum for
# the zip is trusted. Dotfiles owns the executable and nothing else: no
# Terraform Cloud token, no ~/.terraform.d configuration, no MCP registration.

if ! declare -F release_target >/dev/null 2>&1; then
	# shellcheck source=scripts/lib/arch.sh
	source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/arch.sh"
fi

TERRAFORM_MCP_KEY_FINGERPRINT=C874011F0AB405110D02105534365D9472D7468F
TERRAFORM_MCP_KEY_URL=https://www.hashicorp.com/.well-known/pgp-key.txt
TERRAFORM_MCP_API=https://api.releases.hashicorp.com/v1/releases/terraform-mcp-server/latest
TERRAFORM_MCP_RELEASES=https://releases.hashicorp.com/terraform-mcp-server

terraform_mcp_install_path() { printf '%s\n' "$HOME/.local/bin/terraform-mcp-server"; }
terraform_mcp_stamp() { printf '%s\n' "$HOME/.local/share/dotfiles/terraform_mcp.version"; }

terraform_mcp_command() {
	if command -v terraform-mcp-server >/dev/null 2>&1; then
		command -v terraform-mcp-server
	elif [[ -x "$(terraform_mcp_install_path)" ]]; then
		terraform_mcp_install_path
	else
		return 1
	fi
}

terraform_mcp_is_dotfiles_owned() {
	local command_path stamp
	command_path="$(terraform_mcp_command 2>/dev/null)" || return 1
	[[ "$command_path" == "$(terraform_mcp_install_path)" ]] || return 1
	stamp="$(terraform_mcp_stamp)"
	[[ -f "$stamp" && ! -L "$stamp" ]] || return 1
	[[ "$(<"$stamp")" =~ ^v[0-9]+\.[0-9]+\.[0-9]+([+-][0-9A-Za-z.-]+)?$ ]]
}

# Its --version prints a banner line, then "Version: 1.4.1".
terraform_mcp_version_of() {
	local version
	version="$("$1" --version 2>/dev/null | sed -n 's/^Version: *v\{0,1\}\([0-9][0-9A-Za-z.+-]*\)$/\1/p' | head -n1)"
	[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+ ]] || return 1
	printf 'v%s\n' "$version"
}

terraform_mcp_installed_tag() {
	local command_path
	command_path="$(terraform_mcp_command 2>/dev/null)" || return 1
	terraform_mcp_version_of "$command_path"
}

# linux_amd64, linux_arm64 or darwin_arm64.
terraform_mcp_platform() {
	local target
	target="$(release_target)" || return 1
	printf '%s\n' "${target/ /_}"
}

# The latest stable version, such as 1.4.1.
terraform_mcp_latest_version() {
	local json
	json="$(curl -fsSL --max-time 30 "$TERRAFORM_MCP_API")" || return 1
	python3 -c '
import json
import re
import sys

version = json.load(sys.stdin).get("version", "")
if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
    raise SystemExit(1)
print(version)
' <<<"$json"
}

# terraform_mcp_verified_digest <version> <platform> <directory>: prints the zip's
# SHA-256 from a SHA256SUMS file whose signature checks out against the pinned
# key. Fails, printing nothing, otherwise.
terraform_mcp_verified_digest() {
	local version="$1" platform="$2" directory="$3" sums signature status
	sums="$directory/terraform-mcp-server_${version}_SHA256SUMS"
	signature="$sums.72D7468F.sig"
	command -v gpg >/dev/null 2>&1 || {
		echo "  gpg is required to verify the Terraform MCP server release; the system packages component installs it." >&2
		return 1
	}
	curl -fsSL --max-time 60 -o "$sums" "$TERRAFORM_MCP_RELEASES/$version/${sums##*/}" || return 1
	curl -fsSL --max-time 60 -o "$signature" "$TERRAFORM_MCP_RELEASES/$version/${signature##*/}" || return 1
	curl -fsSL --max-time 60 -o "$directory/hashicorp.asc" "$TERRAFORM_MCP_KEY_URL" || return 1
	mkdir -m 700 "$directory/gnupg" || return 1
	GNUPGHOME="$directory/gnupg" gpg --batch --quiet --import "$directory/hashicorp.asc" 2>/dev/null || return 1
	status="$(GNUPGHOME="$directory/gnupg" gpg --batch --status-fd 1 --verify "$signature" "$sums" 2>/dev/null)" || {
		echo "  The Terraform MCP server checksums are not signed by HashiCorp; refusing to install." >&2
		return 1
	}
	# VALIDSIG's last field is the primary key's fingerprint, whichever subkey
	# signed: only the pinned HashiCorp key is accepted.
	awk -v want="$TERRAFORM_MCP_KEY_FINGERPRINT" '$1 == "[GNUPG:]" && $2 == "VALIDSIG" && $NF == want { found = 1 } END { exit !found }' <<<"$status" || {
		echo "  The Terraform MCP server checksums are signed by an unexpected key; refusing to install." >&2
		return 1
	}
	awk -v name="terraform-mcp-server_${version}_${platform}.zip" '$2 == name && $1 ~ /^[0-9a-f]{64}$/ { print $1; exit }' "$sums" | grep -E '^[0-9a-f]{64}$'
}

terraform_mcp_install_release() {
	local version="$1" platform tmp zip digest actual candidate install_path member
	local -a members=()
	platform="$(terraform_mcp_platform)" || {
		echo "  The Terraform MCP server installer supports only Linux amd64/arm64 and Apple Silicon." >&2
		return 1
	}
	for command_name in curl sha256sum unzip install python3; do
		command -v "$command_name" >/dev/null 2>&1 || {
			echo "  ${command_name} is required to install the Terraform MCP server." >&2
			return 1
		}
	done
	install_path="$(terraform_mcp_install_path)"
	[[ ! -d "$install_path" ]] || return 1
	tmp="$(mktemp -d)" || return 1
	trap '[[ -n "${tmp:-}" ]] && rm -rf -- "$tmp"' RETURN
	log_step "Install Terraform MCP server v${version}"
	digest="$(terraform_mcp_verified_digest "$version" "$platform" "$tmp")" || {
		echo "  Could not verify the Terraform MCP server v${version} release; nothing installed." >&2
		return 1
	}
	zip="$tmp/terraform-mcp-server_${version}_${platform}.zip"
	curl -fsSL --max-time 300 -o "$zip" "$TERRAFORM_MCP_RELEASES/$version/${zip##*/}" || {
		echo "  Failed to download ${zip##*/}." >&2
		return 1
	}
	actual="$(sha256sum "$zip" | awk '{print $1}')"
	if [[ "$actual" != "$digest" ]]; then
		echo "  Terraform MCP server SHA-256 verification failed; refusing to install the download." >&2
		return 1
	fi
	mapfile -t members < <(unzip -Z1 "$zip")
	for member in "${members[@]}"; do
		case "$member" in
		/* | ../* | */../* | */..)
			echo "  Archive member '${member}' escapes the extraction directory; refusing extraction." >&2
			return 1
			;;
		esac
	done
	printf '%s\n' "${members[@]}" | grep -qx terraform-mcp-server || {
		echo "  The archive has no top-level terraform-mcp-server binary; refusing extraction." >&2
		return 1
	}
	unzip -q -o "$zip" terraform-mcp-server -d "$tmp" || return 1
	[[ -f "$tmp/terraform-mcp-server" && ! -L "$tmp/terraform-mcp-server" ]] || return 1
	install -d -m 0755 "$(dirname -- "$install_path")"
	candidate="$(dirname -- "$install_path")/.terraform-mcp-server.candidate.$$"
	install -m 0755 "$tmp/terraform-mcp-server" "$candidate" || return $?
	if [[ "$(terraform_mcp_version_of "$candidate")" != "v${version}" ]]; then
		rm -f -- "$candidate"
		echo "  The downloaded binary did not report v${version}." >&2
		return 1
	fi
	activate_managed_install "$candidate" "$install_path" "" "$(terraform_mcp_stamp)" "" "v${version}" || return $?
	rm -rf -- "$tmp"
	trap - RETURN
	log_ok "Terraform MCP server v${version} installed at ${install_path}"
}

# Installs the latest verified release unless the installed one is as new.
terraform_mcp_sync_latest() {
	local force="${1:-0}" latest installed
	latest="$(terraform_mcp_latest_version)" || {
		echo "  Could not read the latest Terraform MCP server release; preserving the installed binary." >&2
		return 1
	}
	installed="$(terraform_mcp_installed_tag 2>/dev/null || true)"
	if [[ "$force" != 1 && -n "$installed" ]] &&
		[[ "$(printf '%s\n%s\n' "${installed#v}" "$latest" | sort -V | tail -n1)" == "${installed#v}" ]]; then
		log_skip "Terraform MCP server already current at ${installed}"
		return 0
	fi
	terraform_mcp_install_release "$latest"
}

install_terraform_mcp() {
	local existing
	if existing="$(terraform_mcp_command 2>/dev/null)"; then
		if ! terraform_mcp_is_dotfiles_owned; then
			log_warn "Terraform MCP server already exists outside Dotfiles ownership at ${existing}; preserving it"
			return 0
		fi
		if skip_unless_forced "Terraform MCP server already installed"; then
			return 0
		fi
		terraform_mcp_sync_latest 1
		return
	fi
	terraform_mcp_sync_latest
}

check_terraform_mcp() {
	local installed latest action available='—' upgradable=0
	installed="$(terraform_mcp_installed_tag 2>/dev/null || true)"
	if [[ -z "$installed" ]]; then
		installed='not installed'
		action=skip
	elif ! terraform_mcp_is_dotfiles_owned; then
		action=external
	elif latest="$(terraform_mcp_latest_version 2>/dev/null)"; then
		available="v${latest}"
		if [[ "$(printf '%s\n%s\n' "${installed#v}" "$latest" | sort -V | tail -n1)" != "${installed#v}" ]]; then
			action=upgrade
			upgradable=1
		else
			action=current
		fi
	else
		action=unknown
	fi
	printf '%s|%s|%s|%s\n' 'Terraform MCP server' "$installed" "$available" "$action"
	[[ $upgradable -eq 1 ]]
}

upgrade_terraform_mcp() {
	local before after
	if ! terraform_mcp_command >/dev/null 2>&1; then
		log_skip "Terraform MCP server not installed"
		if declare -F upgrade_result_set >/dev/null 2>&1; then upgrade_result_set skipped; fi
		return 0
	fi
	if ! terraform_mcp_is_dotfiles_owned; then
		log_skip "Terraform MCP server is externally managed; preserving it"
		if declare -F upgrade_result_set >/dev/null 2>&1; then upgrade_result_set skipped; fi
		return 0
	fi
	before="$(terraform_mcp_installed_tag 2>/dev/null || true)"
	terraform_mcp_sync_latest || return $?
	after="$(terraform_mcp_installed_tag 2>/dev/null || true)"
	if declare -F upgrade_result_set >/dev/null 2>&1; then
		if [[ "$after" != "$before" ]]; then
			upgrade_result_set updated
		else
			upgrade_result_set already-current
		fi
	fi
}
