#!/usr/bin/env bash
# shellcheck disable=SC2016  # Child-shell code.
# PowerShell, the Ubuntu Sans Mono fonts and Obsidian on a simulated Mac.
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

ALL=powershell,ubuntu_sans_mono_fonts,obsidian

# publish_fonts <version>: that release, with one font whose content names it.
publish_fonts() {
	local zip="Ubuntu-Sans-Mono-fonts-v$1.zip"
	python3 -I - "$MAC/files/$zip" "$1" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    z.writestr("Ubuntu-Sans-Mono-fonts/fonts/ttf/UbuntuSansMono-Regular.ttf", sys.argv[2])
PY
	printf '{"tag_name":"v%s","assets":[{"name":"%s","digest":"sha256:%s"}]}' \
		"$1" "$zip" "$(sha256sum "$MAC/files/$zip" | cut -d' ' -f1)" >"$MAC/files/latest"
}

desktop_mac() {
	make_mac "$1"
	APPS="$MAC/Applications" FONTS="$MAC/home/Library/Fonts"
	mkdir -p -- "$APPS" "$MAC/files" "$FONTS"
	echo mine >"$FONTS/Mine.ttf"
	publish_fonts 1.100
	# Homebrew's formula is powershell, its command pwsh.
	printf '#!/bin/sh\necho PowerShell 7.7.1\n' >"$MAC/files/pwsh"
	printf '#!/bin/sh\necho 1.16.2\n' >"$MAC/bin/plutil"
	cat >"$MAC/bin/curl" <<SH
#!/bin/sh
out=/dev/stdout url=
while [ \$# -gt 0 ]; do
	case "\$1" in -o) out="\$2"; shift ;; https://*) url="\$1" ;; esac
	shift
done
file="\${url##*/}"
[ -f "$MAC/files/\$file" ] || exit 22
cat "$MAC/files/\$file" >"\$out"
SH
	chmod +x "$MAC/bin/"{curl,plutil} "$MAC/files/pwsh"
}

# inside <code> [NAME=value...]: code in the installer process.
inside() {
	local code="$1"
	shift
	on_mac DOTFILES_MAC_APPLICATIONS="$APPS" "$@" setsid --wait bash -c '
		export DOTFILES_SOURCE_ONLY=1
		set --
		source "'"$ROOT"'/scripts/install.sh"
		LOG_DIR="$HOME/log"
		dotfiles_repo_gate() { :; }
		'"$code"'
	' </dev/null 2>&1
}
install() { inside main DOTFILES_COMPONENTS="$1"; }

# cli <command> <code>: code inside a loaded dotfiles command.
cli() {
	on_mac DOTFILES_MAC_APPLICATIONS="$APPS" setsid --wait bash -c '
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

test_all_three_install_once() (
	desktop_mac all
	local output fonts="$FONTS/ubuntu-sans-mono"
	output="$(install "$ALL")" || return 1
	[[ "$(<"$MAC/state/installed")" == powershell && -d "$APPS/Obsidian.app" ]] || return 1
	[[ "$(<"$fonts/UbuntuSansMono-Regular.ttf")" == 1.100 && "$(<"$FONTS/Mine.ttf")" == mine ]] || return 1
	[[ "$output" == *'Obsidian 1.16.2 installed at'* && "$output" != *Windows* ]] || return 1
	[[ ! -e "$MAC/home/.local/share/fonts" && -z "$(find "$FONTS" -name '.ubuntu*')" ]] || return 1
	cp "$MAC/files/pwsh" "$MAC/brew/bin/"
	output="$(cli status '_comp_probe_powershell; _comp_probe_ubuntu_sans_mono_fonts; _comp_probe_obsidian')" || return 1
	[[ "$output" == $'installed|PowerShell 7.7.1\ninstalled|1.100 (1 fonts)\ninstalled|1.16.2 (updates itself)' ]] || return 1
	: >"$MAC/state/calls"
	output="$(install "$ALL")" || return 1
	# The summary asks the Python probes too, which know only the Linux folder.
	[[ "$output" == *'3 component(s) look good'* && "$output" != *'[STEP] Install'* ]] && ! grep -q '^install' "$MAC/state/calls" && untouched
)

test_status_names_the_mac_places() (
	desktop_mac missing
	[[ "$(cli status '_comp_probe_ubuntu_sans_mono_fonts; _comp_probe_obsidian')" == $'missing|fonts not in ~/Library/Fonts/ubuntu-sans-mono\nmissing|Obsidian.app not in Applications' ]]
)

test_what_is_there_is_kept() (
	desktop_mac kept
	cp "$MAC/files/pwsh" "$MAC/bin/"
	mkdir -p "$MAC/home/Applications/Obsidian.app"
	local output
	output="$(install powershell,obsidian)" || return 1
	[[ "$output" == *'PowerShell already installed'* && "$output" == *'Obsidian already installed at'*'home/Applications'* ]] || return 1
	! grep -q '^install' "$MAC/state/calls" && untouched
)

test_failures_change_nothing() (
	desktop_mac failures
	local output rc=0
	echo changed >>"$MAC/files/Ubuntu-Sans-Mono-fonts-v1.100.zip"
	: >"$MAC/state/offline"
	output="$(inside 'install_obsidian || echo NO-APP; install_ubuntu_sans_mono_fonts || echo NO-FONTS')" || rc=$?
	[[ "$output" == *'could not resolve host'*NO-APP* && "$output" == *'SHA-256 mismatch'*NO-FONTS* ]] || return 1
	[[ -z "$(ls -A "$APPS")" && "$(ls -A "$FONTS")" == Mine.ttf ]] && untouched
)

test_updates() (
	desktop_mac updates
	install "$ALL" >/dev/null || return 1
	publish_fonts 1.200
	echo powershell >"$MAC/state/outdated"
	: >"$MAC/state/calls"
	local output
	output="$(cli update 'check_ubuntu_sans_mono; check_obsidian || true')" || return 1
	[[ "$output" == *'Ubuntu Sans Mono fonts|1.100|1.200|'*'Obsidian|1.16.2|updates itself|external' ]] || return 1
	output="$(cli update 'upgrade_ubuntu_sans_mono; upgrade_obsidian; upgrade_homebrew')" || return 1
	[[ "$output" == *'Obsidian updates itself'* && "$(<"$FONTS/ubuntu-sans-mono/UbuntuSansMono-Regular.ttf")" == 1.200 ]] || return 1
	grep -qx 'upgrade --formula powershell' "$MAC/state/calls" && ! grep -q cask "$MAC/state/calls" && untouched
)

check 'PowerShell, the fonts and Obsidian install once' test_all_three_install_once
check 'status names where a Mac keeps them' test_status_names_the_mac_places
check 'a PowerShell or Obsidian already there is kept' test_what_is_there_is_kept
check 'a failed download changes nothing' test_failures_change_nothing
check 'updates replace the fonts and leave Obsidian to itself' test_updates

finish_tests
