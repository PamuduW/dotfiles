#!/usr/bin/env bash
# shellcheck disable=SC2016  # Child-shell code.
# The npm command-line tools and their browser on a simulated Mac. npm, nvm and
# the browser are stand-ins; each tool needs `node` on PATH, as the real ones do,
# and the browser needs its data files beside the path it was started by.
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

BROWSER=chrome-headless-shell-mac-arm64

# tools_mac <name>: nvm has Node 26.15.1 as its pinned default, and 24.1.0.
tools_mac() {
	make_mac "$1"
	local nvm="$MAC/home/.nvm" version
	mkdir -p -- "$nvm/alias"
	: >"$MAC/home/.hushlogin"
	echo v26.15.1 >"$nvm/alias/default"
	echo 1.0.0 >"$MAC/state/next"
	for version in v26.15.1 v24.1.0; do
		mkdir -p -- "$nvm/versions/node/$version/bin"
		printf '#!/bin/bash\n[[ "$1" != --version ]] || { echo %s; exit; }\nexec /bin/bash "$@"\n' "$version" \
			>"$nvm/versions/node/$version/bin/node"
		cat >"$nvm/versions/node/$version/bin/npm" <<SH
#!/bin/bash
state="$MAC/state"
SH
		cat >>"$nvm/versions/node/$version/bin/npm" <<'SH'
case "$1" in
--version) echo 12.2.3 ;;
view) cat "$state/next" ;;
install)
	[[ "$*" == *--ignore-scripts* && "$PUPPETEER_SKIP_DOWNLOAD" == 1 ]] || exit 90
	echo "${*: -1}" >>"$state/npm.calls"
	case "${*: -1}" in
	markdownlint-cli2@*) tool=markdownlint-cli2 ;;
	cspell@*) tool=cspell ;;
	@mermaid-js/mermaid-cli@*) tool=mmdc ;;
	@playwright/cli@*) tool=playwright-cli ;;
	esac
	bin="$3/node_modules/.bin"
	mkdir -p "$bin"
	printf '#!/usr/bin/env node\n[[ "$1" != --version ]] || { echo %s; exit; }\n"${PUPPETEER_EXECUTABLE_PATH:-$PLAYWRIGHT_MCP_EXECUTABLE_PATH}" page\n' \
		"$(<"$state/next")" >"$bin/$tool"
	chmod +x "$bin/$tool" ;;
esac
SH
		chmod +x "$nvm/versions/node/$version/bin/"*
	done
	cat >"$nvm/nvm.sh" <<'SH'
nvm() { [[ "$1" != which ]] || echo "$NVM_DIR/versions/node/v26.15.1/bin/node"; }
PATH="${NVM_DIR:-$HOME/.nvm}/versions/node/v26.15.1/bin:$PATH"
SH
	cat >"$MAC/bin/curl" <<SH
#!/bin/sh
echo "\$*" >>"$MAC/state/curl.calls"
while [ \$# -gt 1 ]; do [ "\$1" != -o ] || out="\$2"; shift; done
case "\$1" in
*last-known-good-versions*) cat "$MAC/versions.json" ;;
*/$BROWSER.zip) cp "$MAC/browser.zip" "\$out" ;;
*) exit 22 ;;
esac
SH
	chmod +x "$MAC/bin/curl"
	serve_browser 155.0.1.1
}

# serve_browser <version>
serve_browser() {
	local dir="$MAC/payload/$BROWSER"
	mkdir -p -- "$dir"
	: >"$dir/icudtl.dat"
	cat >"$dir/chrome-headless-shell" <<SH
#!/bin/sh
[ "\$1" != --version ] || { echo "Google Chrome for Testing $1"; exit; }
[ -e "\$(dirname "\$0")/icudtl.dat" ] || { echo "icudtl.dat not found in bundle" >&2; exit 1; }
echo "rendered \$*"
SH
	python3 -I -c '
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w") as z:
    for name in ("chrome-headless-shell", "icudtl.dat"):
        z.write(f"{sys.argv[2]}/{sys.argv[3]}/{name}", f"{sys.argv[3]}/{name}")
' "$MAC/browser.zip" "$MAC/payload" "$BROWSER"
	printf '{"channels":{"Stable":{"version":"%s","downloads":{"chrome-headless-shell":[{"platform":"mac-arm64","url":"%s"}]}}}}\n' "$1" \
		"https://storage.googleapis.com/chrome-for-testing-public/$1/mac-arm64/$BROWSER.zip" >"$MAC/versions.json"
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

# update <code>: code inside a loaded update command.
update() {
	on_mac setsid --wait bash -c '
		export DOTFILES_SOURCE_ONLY=1
		set --
		source "'"$ROOT"'/bin/bin/dotfiles"
		dotfiles_load_command update
		_load_nvm
		'"$1"'
	' </dev/null 2>&1
}

# agent_shell [NAME=value...] <code>: a login shell without a terminal, as an
# agent or editor starts one.
agent_shell() {
	on_mac "${@:1:$#-1}" TERM=dumb setsid --wait "$MAC/brew/bin/bash" -lc "${*: -1}" </dev/null 2>"$MAC/shell.err"
}

untouched() { [[ ! -s "$FORBIDDEN" ]] || {
	cat "$FORBIDDEN" >&2
	return 1
}; }

test_the_tools_install_once_and_run_for_an_agent() (
	tools_mac install
	local output all=dotfiles,chrome_headless,markdownlint_cli2,cspell,mermaid_cli,playwright_cli
	output="$(install "$all")" || return 1
	[[ "$(sort "$MAC/state/npm.calls")" == $'@mermaid-js/mermaid-cli@1.0.0\n@playwright/cli@1.0.0\ncspell@1.0.0\nmarkdownlint-cli2@1.0.0' ]] || return 1
	[[ "$output" == *'8 component(s) look good'* && "$output" == *'Chrome for Testing 155.0.1.1'* ]] || return 1
	output="$(agent_shell 'markdownlint-cli2 --version; cspell --version; mmdc; playwright-cli; chrome-headless-shell x')" || return 1
	[[ "$output" == $'1.0.0\n1.0.0\nrendered page\nrendered page\nrendered x' ]] || return 1
	output="$(install "$all")" || return 1
	[[ "$output" == *'Chrome headless shell already installed'*'CSpell already installed'* ]] || return 1
	[[ "$(wc -l <"$MAC/state/npm.calls")" -eq 4 && "$(grep -c zip "$MAC/state/curl.calls")" -eq 1 ]] && untouched
)

test_an_update_replaces_the_browser_and_a_tool() (
	tools_mac update
	install chrome_headless,cspell >/dev/null || return 1
	serve_browser 155.0.2.2
	echo 1.1.0 >"$MAC/state/next"
	local output
	output="$(update 'check_chrome_headless; check_cspell; upgrade_chrome_headless; upgrade_cspell')" || return 1
	[[ "$output" == *'155.0.1.1|155.0.2.2|upgrade'*'CSpell|1.0.0|1.1.0|upgrade'* ]] || return 1
	[[ "$("$MAC/home/.local/bin/chrome-headless-shell" --version)" == *155.0.2.2 ]] || return 1
	[[ "$("$MAC/home/.local/bin/chrome-headless-shell" y)" == 'rendered y' ]] || return 1
	[[ "$(update 'check_chrome_headless; check_cspell || true' || true)" == *'155.0.2.2|155.0.2.2|current'* ]] && untouched
)

test_an_agent_shell_gets_the_right_node() (
	tools_mac shells
	local nvm="$MAC/home/.nvm/versions/node" chosen
	install dotfiles >/dev/null || return 1
	printf '#!/bin/sh\necho homebrew\n' >"$MAC/brew/bin/node"
	chmod +x "$MAC/brew/bin/node"
	[[ "$(agent_shell 'node --version')" == v26.15.1 ]] || return 1
	# A version the caller chose stays, whatever macOS did to the order.
	chosen="$MAC/bin:/usr/bin:/bin:$MAC/brew/bin:$nvm/v24.1.0/bin"
	[[ "$(agent_shell PATH="$chosen" 'node --version; tr : "\n" <<<"$PATH" | sort | uniq -d')" == v24.1.0 ]] || return 1
	[[ "$(agent_shell 'type -P git')" == "$MAC/home/bin/git" && ! -s "$MAC/shell.err" ]] || return 1
	# A default that names no single version is left to nvm.
	echo 'lts/*' >"$MAC/home/.nvm/alias/default"
	[[ "$(agent_shell 'node --version; echo "$PATH"')" == homebrew$'\n'* && ! -s "$MAC/shell.err" ]] || return 1
	unlink "$MAC/home/.nvm/alias/default"
	[[ "$(agent_shell 'node; echo "${_dotfiles_node-gone}"')" == $'homebrew\ngone' && ! -s "$MAC/shell.err" ]]
)

check 'the npm tools and browser install once and run for an agent' test_the_tools_install_once_and_run_for_an_agent
check 'an update replaces the browser and an npm tool' test_an_update_replaces_the_browser_and_a_tool
check 'an agent shell gets the chosen or pinned Node' test_an_agent_shell_gets_the_right_node

finish_tests
