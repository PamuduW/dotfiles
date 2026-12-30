#!/usr/bin/env bash
# shellcheck disable=SC2016  # Child-shell code.
# Cursor, Codex, Claude Code and Antigravity on a simulated Mac. The vendors'
# installers are stand-ins with the parts Dotfiles relies on: where each puts
# its files, and when Codex's edits a shell profile.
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

ALL=cursor_cli,codex_cli,claude_cli,antigravity_cli

# agents_mac <name>
agents_mac() {
	make_mac "$1"
	: >"$MAC/home/.hushlogin"
	local vendor="$MAC/vendor"
	mkdir -p -- "$vendor"
	cat >"$vendor/tool" <<'SH'
#!/bin/sh
[ "$1" != update ] || { echo "$0 update" >>"$HOME/updates"; exit "$(cat "$HOME/update-exit" 2>/dev/null || echo 0)"; }
SH
	cat >"$vendor/cursor.sh" <<'SH'
dir="$HOME/.local/share/cursor-agent/versions/1"
mkdir -p "$dir" "$HOME/.local/bin"
cp "$VENDOR/tool" "$dir/cursor-agent"; echo 'echo 2026.12.29-abc' >>"$dir/cursor-agent"
ln -sf "$dir/cursor-agent" "$HOME/.local/bin/agent"
ln -sf "$dir/cursor-agent" "$HOME/.local/bin/cursor-agent"
SH
	cat >"$vendor/codex.sh" <<'SH'
[ "$CODEX_NON_INTERACTIVE" = 1 ] || exit 90
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo '# >>> Codex installer >>>' >>"$HOME/.bash_profile" ;; esac
root="$HOME/.codex/packages/standalone"
mkdir -p "$root/releases/1/bin" "$HOME/.local/bin"
printf '#!/bin/sh\necho codex-cli 0.150.1\n' | tee "$root/releases/1/bin/codex" >"$root/releases/1/bin/codex-code-mode-host"
chmod +x "$root/releases/1/bin/"*
ln -sfn releases/1 "$root/current"
ln -sf "$root/current/bin/codex" "$HOME/.local/bin/codex"
SH
	cat >"$vendor/claude.sh" <<'SH'
mkdir -p "$HOME/.local/bin"
cp "$VENDOR/tool" "$HOME/.local/bin/claude"; echo "echo '2.1.358 (Claude Code)'" >>"$HOME/.local/bin/claude"
SH
	cp -- "$vendor/tool" "$vendor/antigravity"
	echo 'echo 1.6.6' >>"$vendor/antigravity"
	chmod +x "$vendor/tool" "$vendor/antigravity"
	tar -czf "$vendor/agy.tar.gz" -C "$vendor" antigravity
	printf '{"version":"1.6.6","url":"https://storage.googleapis.com/antigravity-public/darwin-arm/cli_mac_arm64.tar.gz","sha512":"%s"}' \
		"$(sha512sum "$vendor/agy.tar.gz" | cut -d' ' -f1)" >"$vendor/agy.json"
	cat >"$MAC/bin/curl" <<SH
#!/bin/sh
out=/dev/stdout
while [ \$# -gt 1 ]; do [ "\$1" != -o ] || out="\$2"; shift; done
echo "\$1" >>"$MAC/state/urls"
case "\$1" in
https://cursor.com/install) cat "$vendor/cursor.sh" >"\$out" ;;
https://chatgpt.com/codex/install.sh) cat "$vendor/codex.sh" >"\$out" ;;
https://claude.ai/install.sh) cat "$vendor/claude.sh" >"\$out" ;;
*/manifests/darwin_arm64.json) cat "$vendor/agy.json" ;;
*/cli_mac_arm64.tar.gz) cat "$vendor/agy.tar.gz" >"\$out" ;;
https://releases.openai.com/codex/channels/latest) echo '{"tag_name":"rust-v0.150.1"}' ;;
*) exit 22 ;;
esac
SH
	chmod +x "$MAC/bin/curl"
	: >"$MAC/state/urls"
}

# install <components>: the real entry point, without the checkout update.
install() {
	on_mac VENDOR="$MAC/vendor" DOTFILES_COMPONENTS="$1" setsid --wait bash -c '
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
	on_mac VENDOR="$MAC/vendor" setsid --wait bash -c '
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

test_the_agents_install_once_and_leave_profiles_alone() (
	agents_mac install
	install dotfiles >/dev/null || return 1
	local profile output
	profile="$(<"$MAC/home/.bash_profile")"
	output="$(install "$ALL")" || return 1
	[[ "$output" == *' 4 component(s) look good'* ]] || return 1
	[[ "$(<"$MAC/home/.bash_profile")" == "$profile" ]] || return 1
	[[ -z "$(find "$MAC/home" -maxdepth 1 \( -name '.z*' -o -name .profile \))" ]] || return 1
	output="$(on_mac TERM=dumb setsid --wait "$MAC/brew/bin/bash" -lc 'agent; codex; claude; agy' </dev/null 2>/dev/null)" || return 1
	[[ "$output" == $'2026.12.29-abc\ncodex-cli 0.150.1\n2.1.358 (Claude Code)\n1.6.6' ]] || return 1
	: >"$MAC/state/urls"
	output="$(install "$ALL")" || return 1
	[[ ! -s "$MAC/state/urls" && "$output" == *'Codex CLI is installed'* ]] && untouched
)

test_the_cursor_editor_is_not_the_agent() (
	agents_mac editor
	printf '#!/bin/sh\necho 3.1.0\n' >"$MAC/brew/bin/cursor"
	chmod +x "$MAC/brew/bin/cursor"
	[[ "$(cli status _comp_probe_cursor_cli)" == missing* ]] || return 1
	install cursor_cli >/dev/null || return 1
	[[ "$(cli status _comp_probe_cursor_cli)" == 'installed|2026.12.29-abc' ]]
)

test_a_slow_first_start_is_not_a_failure() (
	agents_mac slow
	mkdir -p -- "$MAC/home/.local/bin"
	printf '#!/bin/sh\nsleep 3.5\necho 2.1.358\n' >"$MAC/home/.local/bin/claude"
	chmod +x "$MAC/home/.local/bin/claude"
	[[ "$(cli status _comp_probe_claude_cli)" == 'installed|2.1.358' ]] || return 1
	[[ "$(cli status 'COMP_PROBE_TIMEOUT_SECONDS=0.1; _comp_probe_claude_cli')" == *'timed out' ]] || return 1
	# Elsewhere the limit stays as it was.
	[[ "$(OSTYPE=linux-gnu bash -c 'source "$1"; echo "${COMP_PROBE_TIMEOUT_SECONDS-unset}"' _ "$ROOT/scripts/lib/components/probes.sh")" == unset ]]
)

test_a_homebrew_codex_is_kept_and_explained() (
	agents_mac brew-codex
	local output rc=0
	printf '#!/bin/sh\necho codex-cli 0.149.0\n' >"$MAC/brew/bin/codex"
	chmod +x "$MAC/brew/bin/codex"
	output="$(install codex_cli)" || rc=$?
	[[ "$rc" -eq 4 && "$output" == *'Homebrew installed it.'*'brew uninstall --cask codex'* ]] || return 1
	[[ -x "$MAC/brew/bin/codex" && ! -e "$MAC/home/.codex" && ! -s "$MAC/state/urls" ]] && untouched
)

test_updates_use_each_vendors_way() (
	agents_mac update
	install "$ALL" >/dev/null || return 1
	: >"$MAC/state/urls"
	local output code='
		for tool in cursor codex claude antigravity; do
			"check_${tool}_cli" || true
			_run_upgrade_step "$tool" retry "upgrade_${tool}_cli" || true
			echo "RESULT $tool ${UPGRADE_STEP_RESULT[$tool]}"
		done
	'
	output="$(cli update "$code")" || return 1
	[[ "$output" == *'Codex CLI|codex-cli 0.150.1|0.150.1|current'* && "$output" == *'Antigravity CLI|1.6.6|1.6.6|current'* ]] || return 1
	[[ "$output" == *'RESULT codex already-current'* && "$output" != *failed* ]] || return 1
	[[ "$(wc -l <"$MAC/home/updates")" -eq 3 ]] && ! grep -q install "$MAC/state/urls" || return 1
	# A signed-out Cursor cannot update itself.
	echo 1 >"$MAC/home/update-exit"
	output="$(cli update "$code")" || return 1
	[[ "$output" == *'RESULT cursor recovered'*'RESULT claude failed'* ]] || return 1
	grep -Fxq https://cursor.com/install "$MAC/state/urls" && untouched
)

check 'the agent tools install once and leave shell profiles alone' test_the_agents_install_once_and_leave_profiles_alone
check 'the Cursor editor is not taken for the Cursor agent' test_the_cursor_editor_is_not_the_agent
check 'a slow first start on a Mac is not reported as a failure' test_a_slow_first_start_is_not_a_failure
check 'a Homebrew Codex is kept and explained' test_a_homebrew_codex_is_kept_and_explained
check 'each agent tool updates in its own way' test_updates_use_each_vendors_way

finish_tests
