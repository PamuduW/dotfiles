#!/usr/bin/env bash
# shellcheck disable=SC2016  # Child-shell code.
# direnv, Go, Graphify and the Terraform MCP server on a simulated Mac. The
# downloads are stand-ins under their published Mac names; any other name is
# refused, as the real sites would.
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$TEST_DIR/.." && pwd)"
# shellcheck source=tests/lib/harness.sh
source "$TEST_DIR/lib/harness.sh"
test_harness_init
PATH="$ORIGINAL_PATH"
export PATH
test_harness_report_init
# shellcheck source=tests/lib/macos.sh
source "$TEST_DIR/lib/macos.sh"

ALL=dotfiles,direnv,go,graphify_cli,terraform_mcp

# release_json <version> <asset> <file>
release_json() {
	printf '{"tag_name":"v%s","assets":[{"name":"%s","digest":"sha256:%s"}]}' "$1" "$2" "$(sha256sum "$3" | cut -d' ' -f1)"
}

# dev_mac <name>
dev_mac() {
	make_mac "$1"
	: >"$MAC/home/.hushlogin"
	local files="$MAC/files" zip=terraform-mcp-server_1.4.1_darwin_arm64.zip
	mkdir -p -- "$files"
	cat >"$files/direnv.darwin-arm64" <<'SH'
#!/bin/sh
case "$1" in version) echo 2.38.2 ;; hook) echo 'HOOKED=yes' ;; esac
SH
	cat >"$files/asdf" <<'SH'
#!/bin/bash
case "$1 $2" in
"version ") echo 'asdf version v0.20.3' ;;
"plugin list") cat "$HOME/.asdf/plugins" 2>/dev/null ;;
"plugin add") echo "$3" >>"$HOME/.asdf/plugins" ;;
"install golang") echo install >>"$HOME/go.calls" ;;
"set -u") echo "$3 1.27.1" >"$HOME/.tool-versions" ;;
"reshim golang")
	mkdir -p "$HOME/.asdf/shims"
	printf '#!/bin/sh\necho go version go1.27.1 darwin/arm64\n' >"$HOME/.asdf/shims/go"
	chmod +x "$HOME/.asdf/shims/go" ;;
"latest golang") echo 1.27.1 ;;
"current golang") printf 'golang          1.27.1          %s/.tool-versions\n' "$HOME" ;;
esac
SH
	cat >"$files/uv.sh" <<'SH'
mkdir -p "$HOME/.local/bin"
[ -n "$UV_NO_MODIFY_PATH" ] || echo '. "$HOME/.local/bin/env"' >>"$HOME/.bash_profile"
cat >"$HOME/.local/bin/uv" <<'UV'
#!/bin/sh
case "$2" in
list) [ ! -e "$HOME/.local/bin/graphify" ] || echo 'graphifyy v0.9.138' ;;
install)
	[ "$3" = --no-python-downloads ] || exit 90
	printf '#!/bin/sh\necho graphify 0.9.138\n' >"$HOME/.local/bin/graphify"
	chmod +x "$HOME/.local/bin/graphify" ;;
upgrade) echo upgraded >>"$HOME/uv.calls" ;;
esac
UV
chmod +x "$HOME/.local/bin/uv"
SH
	printf '#!/bin/sh\nprintf "Terraform MCP Server\\nVersion: 1.4.1\\n"\n' >"$files/terraform-mcp-server"
	chmod +x "$files/"{asdf,direnv.darwin-arm64,terraform-mcp-server}
	tar -czf "$files/asdf-v0.20.3-darwin-arm64.tar.gz" -C "$files" asdf
	(cd "$files" && python3 -I -c 'import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.write("terraform-mcp-server")' "$zip")
	(cd "$files" && sha256sum "$zip" >terraform-mcp-server_1.4.1_SHA256SUMS)
	: | tee "$files/terraform-mcp-server_1.4.1_SHA256SUMS.72D7468F.sig" >"$files/pgp-key.txt"
	echo '{"version":"1.4.1"}' >"$files/hashicorp-latest"
	release_json 2.38.2 direnv.darwin-arm64 "$files/direnv.darwin-arm64" >"$files/direnv-latest"
	release_json 0.20.3 asdf-v0.20.3-darwin-arm64.tar.gz "$files/asdf-v0.20.3-darwin-arm64.tar.gz" >"$files/asdf-latest"
	# The signature check itself is covered by test_terraform_mcp_installer.sh.
	cat >"$MAC/brew/bin/gpg" <<'SH'
#!/bin/sh
[ "$GNUPGHOME" != "" ] || exit 90
case "$*" in *--verify*) echo '[GNUPG:] VALIDSIG X 2026 1 0 4 0 1 10 00 C874011F0AB405110D02105534365D9472D7468F' ;; esac
SH
	chmod +x "$MAC/brew/bin/gpg"
	cat >"$MAC/bin/curl" <<SH
#!/bin/sh
out=/dev/stdout url=
while [ \$# -gt 0 ]; do
	case "\$1" in -o) out="\$2"; shift ;; https://*) url="\$1" ;; esac
	shift
done
echo "\$url" >>"$MAC/state/urls"
case "\$url" in
https://api.github.com/repos/direnv/direnv/releases/latest) file=direnv-latest ;;
https://api.github.com/repos/asdf-vm/asdf/releases/latest) file=asdf-latest ;;
https://api.releases.hashicorp.com/*/latest) file=hashicorp-latest ;;
https://astral.sh/uv/install.sh) file=uv.sh ;;
*) file="\${url##*/}" ;;
esac
[ -f "$files/\$file" ] || exit 22
cat "$files/\$file" >"\$out"
SH
	chmod +x "$MAC/bin/curl"
	: >"$MAC/state/urls"
}

# install <components>: the real entry point, without the checkout update.
install() {
	on_mac DOTFILES_COMPONENTS="$1" setsid --wait bash -c '
		export DOTFILES_SOURCE_ONLY=1
		set --
		source "'"$ROOT"'/scripts/install.sh"
		LOG_DIR="$HOME/log"
		dotfiles_repo_gate() { :; }
		main
	' </dev/null 2>&1
}

# cli <command> <code>: code inside a loaded dotfiles command.
cli() {
	on_mac setsid --wait bash -c '
		export DOTFILES_SOURCE_ONLY=1
		set --
		source "'"$ROOT"'/bin/bin/dotfiles"
		dotfiles_load_command "'"$1"'"
		'"$2"'
	' </dev/null 2>&1
}

untouched() { [[ ! -s "$FORBIDDEN" ]] || {
	cat "$FORBIDDEN" >&2
	return 1
}; }

test_the_tools_install_and_reach_every_shell() (
	dev_mac install
	local output profile before
	before="$(cksum <"$ROOT/bash/.bashrc")"
	output="$(install "$ALL")" || {
		printf '%s\n' "$output" >&2
		return 1
	}
	profile="$(<"$MAC/home/.bash_profile")"
	[[ "$output" == *' 7 component(s) look good'* && "$profile" != *'.local/bin/env'* ]] || return 1
	[[ "$(cksum <"$ROOT/bash/.bashrc")" == "$before" ]] || return 1
	# An agent's shell, then a person's.
	output="$(on_mac TERM=dumb setsid --wait "$MAC/brew/bin/bash" -lc 'direnv version; go version; graphify; terraform-mcp-server; echo "${HOOKED:-no}"' </dev/null 2>/dev/null)" || return 1
	[[ "$output" == $'2.38.2\ngo version go1.27.1 darwin/arm64\ngraphify 0.9.138\nTerraform MCP Server\nVersion: 1.4.1\nno' ]] || return 1
	output="$(on_mac HISTFILE=/dev/null TERM=dumb setsid --wait "$MAC/brew/bin/bash" -lic 'type -P go; echo "$HOOKED"; tr : "\n" <<<"$PATH" | sort | uniq -d' </dev/null 2>/dev/null)" || return 1
	[[ "$output" == "$MAC/home/.asdf/shims/go"$'\nyes' ]] || return 1
	: >"$MAC/state/urls"
	output="$(install "$ALL")" || return 1
	[[ "$output" == *'direnv already current at 2.38.2'* && "$output" == *'Terraform MCP server already installed'* ]] || return 1
	# Only a question about the newest direnv, no download.
	[[ "$(<"$MAC/state/urls")" == https://api.github.com/repos/direnv/direnv/releases/latest ]] && untouched
)

test_status_finds_the_tools_from_a_plain_shell() (
	dev_mac status
	install go,terraform_mcp >/dev/null || return 1
	[[ "$(cli status _comp_probe_terraform_mcp)" == 'installed|v1.4.1 (Dotfiles managed)' ]] || return 1
	[[ "$(cli status _comp_probe_go)" == installed*1.27.1* ]] || return 1
	[[ "$(cli update 'check_go || true')" == 'Go (asdf)|1.27.1|1.27.1|current' ]]
)

test_a_bad_download_installs_nothing() (
	dev_mac bad
	local tool output rc=0
	for tool in direnv.darwin-arm64 asdf-v0.20.3-darwin-arm64.tar.gz terraform-mcp-server_1.4.1_darwin_arm64.zip; do
		echo changed >>"$MAC/files/$tool"
	done
	output="$(install direnv,go,terraform_mcp)" || rc=$?
	[[ "$rc" -eq 4 && "$output" == *'direnv SHA-256 verification failed'* && "$output" == *'asdf SHA-256 verification failed'* && "$output" == *'server SHA-256 verification failed'* ]] || return 1
	[[ -z "$(find "$MAC/home/.local/bin" "$MAC/home/.asdf/bin" -type f)" ]] && untouched
)

test_a_missing_gpg_is_explained() (
	dev_mac no-gpg
	printf '#!/bin/sh\nexit 1\n' >"$MAC/brew/bin/gpg"
	local output rc=0
	output="$(install terraform_mcp)" || rc=$?
	[[ "$rc" -eq 4 && "$output" == *'nothing installed'* && ! -e "$MAC/home/.local/bin/terraform-mcp-server" ]] || return 1
	output="$(cli status 'source "$DOTFILES_DIR/scripts/lib/installers/terraform_mcp.sh"; command() { [[ "$*" != "-v gpg" ]] && builtin command "$@"; }; terraform_mcp_verified_digest 1.4.1 darwin_arm64 "$HOME"' || true)"
	[[ "$output" == *'the system packages component installs it'* ]] || return 1
	grep -q '^gnupg  #' "$ROOT/packages/packages-macos.txt"
)

check 'the tools install once and reach agent and interactive shells' test_the_tools_install_and_reach_every_shell
check 'status finds the tools from a shell that did not read .bashrc' test_status_finds_the_tools_from_a_plain_shell
check 'a changed download installs nothing' test_a_bad_download_installs_nothing
check 'an unusable or missing gpg stops the Terraform server' test_a_missing_gpg_is_explained

finish_tests
