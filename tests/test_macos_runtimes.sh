#!/usr/bin/env bash
# shellcheck disable=SC2016  # Child-shell code.
# Git settings, Python and Node.js on a simulated Mac. pip, nvm and Homebrew are
# stand-ins that keep their state in the fixture home; everything between them
# and the command line is the real code.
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

user_site() { HOME="$MAC/home" python3 -S -c 'import site; print(site.getusersitepackages())'; }

# python_mac <name>: python3 without this machine's own libraries, and a pip
# that writes to the user folder. "next" holds the version it installs.
python_mac() {
	make_mac "$1"
	unlink "$MAC/brew/bin/python3"
	echo 1.0 >"$MAC/state/next"
	cat >"$MAC/brew/bin/python3" <<SH
#!/bin/bash
real="$(readlink -f "$(command -v python3)")" state="$MAC/state"
SH
	cat >>"$MAC/brew/bin/python3" <<'SH'
site="$("$real" -S -c 'import site; print(site.getusersitepackages())')"
case "$1 ${2:-} ${3:-}" in
"-m pip --version") echo "pip 99" ;;
"-m pip index") [[ ! -e "$state/pip.offline" ]] || { echo 'ERROR: No matching distribution found' >&2; exit 1; } ;;
"-m pip install")
	shift 3
	echo "$*" >>"$state/pip.calls"
	# As the real one: offline, an upgrade of something installed "succeeds".
	[[ ! -e "$state/pip.offline" || "$*" != *--upgrade* ]] || exit 0
	[[ ! -e "$state/pip.offline" ]] || { echo 'ERROR: No matching distribution found' >&2; exit 1; }
	[[ "$*" == "--user --break-system-packages --only-binary :all: --no-warn-script-location "* ]] || exit 90
	for name in "${@:6}"; do
		case "$name" in
		--upgrade) continue ;;
		pillow) module=PIL ;;
		python-docx) module=docx ;;
		beautifulsoup4) module=bs4 ;;
		PyYAML | pyyaml) module=yaml ;;
		*) module="$name" ;;
		esac
		mkdir -p "$site/${name,,}.dist-info"
		: >"$site/$module.py"
		printf 'Metadata-Version: 2.1\nName: %s\nVersion: %s\n' "$name" "$(<"$state/next")" \
			>"$site/${name,,}.dist-info/METADATA"
	done
	;;
*) PYTHONPATH="$site" exec "$real" -S "$@" ;;
esac
SH
	chmod +x "$MAC/brew/bin/python3"
}
pip_calls() { [[ ! -e "$MAC/state/pip.calls" ]] || cat "$MAC/state/pip.calls"; }

test_git_settings_keep_what_is_there() (
	make_mac git
	local config="$MAC/home/.gitconfig" before
	mkdir -p -- "$MAC/home/.config/git"
	printf '[user]\n\tname = Mine\n[credential]\n\thelper = custom\n[includeIf "gitdir:~/work/"]\n\tpath = ~/work.inc\n' >"$config"
	printf '.DS_Store' >"$MAC/home/.config/git/ignore"
	[[ "$(install git_credential)" == *'credential helper + recursive submodule defaults'* ]] || return 1
	[[ "$("$REAL_GIT" config -f "$config" --get-all credential.helper)" == custom ]] || return 1
	[[ "$("$REAL_GIT" config -f "$config" user.name)" == Mine ]] || return 1
	[[ "$("$REAL_GIT" config -f "$config" 'includeIf.gitdir:~/work/.path')" == *work.inc ]] || return 1
	[[ "$("$REAL_GIT" config -f "$config" push.recurseSubmodules)" == check ]] || return 1
	[[ "$(head -n 2 "$MAC/home/.config/git/ignore")" == $'.DS_Store\n**/.boost/hook-meta/' ]] || return 1
	before="$(cat "$config" "$MAC/home/.config/git/ignore")"
	install git_credential >/dev/null || return 1
	[[ "$(cat "$config" "$MAC/home/.config/git/ignore")" == "$before" ]] && untouched
)

test_python_installs_only_what_is_missing() (
	python_mac python
	local output site
	site="$(user_site)"
	mkdir -p -- "$site"
	# The operator's own copy: importable, so never replaced.
	echo 'mine = 1' >"$site/yaml.py"
	output="$(install python)" || return 1
	[[ "$output" == *'pipx + 8 libraries for this user'* && "$output" == *'pipx, 8 libraries; python3 pip venv ready'* ]] || return 1
	[[ "$(pip_calls | wc -l)" -eq 1 && "$(pip_calls)" != *PyYAML* && "$(<"$site/yaml.py")" == 'mine = 1' ]] || return 1
	grep -Fxq pipx "$MAC/state/installed" || return 1
	[[ -z "$(find "$MAC/brew" -name '*.dist-info')" ]] || return 1
	output="$(install python)" || return 1
	[[ "$output" == *'Python libraries already installed'* && "$(pip_calls | wc -l)" -eq 1 ]] && untouched
)

test_a_failed_python_install_is_reported() (
	python_mac python-offline
	: >"$MAC/state/pip.offline"
	local output rc=0
	output="$(install python)" || rc=$?
	[[ "$rc" -eq 4 && "$output" == *'No matching distribution found'* && "$output" == *'libraries not installe'*failed* ]]
)

test_a_new_python_version_is_noticed() (
	python_mac python-moved
	install python >/dev/null || return 1
	[[ "$(cli status '_comp_probe_python')" == 'installed|pipx, 8 '* ]] || return 1
	# Each Python version has its own library folder.
	mv -- "$MAC/home/.local" "$MAC/home/.local-old"
	[[ "$(cli status '_comp_probe_python')" == 'missing|libraries not installed: '* ]]
)

test_python_update_touches_only_listed_user_libraries() (
	python_mac python-update
	local site output update='upgrade_python_libs; echo "RESULT $UPGRADE_STEP_ACTIVE_RESULT"'
	[[ "$(cli update 'check_python_libs || true')" == *'|not installed|—|skip' ]] || return 1
	[[ "$(cli update "$update")" == *'RESULT skipped' && -z "$(pip_calls)" ]] || return 1
	install python >/dev/null || return 1
	site="$(user_site)"
	mkdir -- "$site/other-1.0.dist-info"
	printf 'Metadata-Version: 2.1\nName: other\nVersion: 1.0\n' >"$site/other-1.0.dist-info/METADATA"
	[[ "$(cli update 'check_python_libs || true')" == 'Python libraries|8 for this user|unchecked|refresh-required' ]] || return 1
	[[ "$(cli update "$update")" == *'RESULT already-current' ]] || return 1
	echo 2.0 >"$MAC/state/next"
	output="$(cli update "$update")" || return 1
	[[ "$output" == *'pyyaml 2.0'*'RESULT updated' && "$(pip_calls)" != *other* ]] || return 1
	: >"$MAC/state/pip.offline"
	! cli update upgrade_python_libs >/dev/null || return 1
	[[ "$(cli update _python_libs_user_versions | grep -c ' 2.0$')" -eq 8 ]] && untouched
)

# A curl that serves nvm's installer: the real one is exercised on the runner.
nvm_mac() {
	make_mac "$1"
	cat >"$MAC/nvm-installer" <<'SH'
#!/usr/bin/env bash
[[ "$PROFILE" == /dev/null ]] || exit 91
bin="$HOME/.nvm/versions/node/v26.15.1/bin"
mkdir -p "$HOME/.nvm/alias" "$bin"
for tool in node npm npx; do
	version=v26.15.1; [[ $tool == node ]] || version=12.2.3
	printf '#!/bin/sh\necho %s\n' "$version" >"$bin/$tool"
	chmod +x "$bin/$tool"
done
cat >"$HOME/.nvm/nvm.sh" <<'NVM'
: "${NVM_DIR:=$HOME/.nvm}"
nvm() {
	case "$1" in
	install) touch "$NVM_DIR/installed"; PATH="$NVM_DIR/versions/node/v26.15.1/bin:$PATH" ;;
	version) [[ -e "$NVM_DIR/installed" ]] && echo v26.15.1 ;;
	version-remote) echo v26.15.1 ;;
	alias) echo "$4" >"$NVM_DIR/alias/default" ;;
	which) echo "$NVM_DIR/versions/node/v26.15.1/bin/node" ;;
	*) return 1 ;;
	esac
}
[[ ! -e "$NVM_DIR/alias/default" ]] || PATH="$NVM_DIR/versions/node/v26.15.1/bin:$PATH"
NVM
SH
	cat >"$MAC/bin/curl" <<SH
#!/bin/sh
echo "\$*" >>"$MAC/state/curl.calls"
while [ \$# -gt 1 ]; do [ "\$1" != -o ] || out="\$2"; shift; done
case "\$1" in *nvm-sh/nvm/v0.41.0/install.sh) cp "$MAC/nvm-installer" "\$out" ;; *) exit 22 ;; esac
SH
	chmod +x "$MAC/bin/curl"
}

test_node_installs_and_reaches_a_new_shell() (
	nvm_mac node
	: >"$MAC/home/.hushlogin"
	local output
	output="$(install nodejs,dotfiles)" || return 1
	[[ "$output" == *'Node.js v26.15.1 installed via nvm'* && "$output" == *'node v26.15.1'* ]] || return 1
	[[ "$(<"$MAC/home/.nvm/alias/default")" == v26.15.1 ]] || return 1
	output="$(on_mac HISTFILE=/dev/null TERM=dumb setsid --wait "$MAC/brew/bin/bash" -lic 'node; npm; npx' </dev/null 2>/dev/null)" || return 1
	[[ "$output" == $'v26.15.1\n12.2.3\n12.2.3' ]] || return 1
	output="$(install nodejs)" || return 1
	[[ "$(wc -l <"$MAC/state/curl.calls")" -eq 1 && "$output" == *'Node.js v26.15.1 already installed'*'node v26.15.1'* ]] && untouched
)

test_an_existing_node_is_kept() (
	nvm_mac own-node
	printf '#!/bin/sh\necho v24.1.0\n' >"$MAC/brew/bin/node"
	chmod +x "$MAC/brew/bin/node"
	[[ "$(install nodejs)" == *'Node.js v24.1.0 already installed'* ]] || return 1
	[[ ! -e "$MAC/home/.nvm" && ! -e "$MAC/state/curl.calls" ]] || return 1
	local output
	output="$(cli update '_run_upgrade_step node retry upgrade_node; echo "RESULT ${UPGRADE_STEP_RESULT[node]}"')" || return 1
	[[ "$output" == *'RESULT skipped' ]] && untouched
)

check 'Git settings keep the helper, identity and ignores that are there' test_git_settings_keep_what_is_there
check 'Python installs only missing libraries, in the user folder' test_python_installs_only_what_is_missing
check 'a failed Python install is reported by library' test_a_failed_python_install_is_reported
check 'libraries left behind by a new Python version are noticed' test_a_new_python_version_is_noticed
check 'a Python update touches only listed user libraries' test_python_update_touches_only_listed_user_libraries
check 'Node.js installs through nvm and reaches a new shell' test_node_installs_and_reaches_a_new_shell
check 'an existing Node.js is kept and not updated' test_an_existing_node_is_kept

finish_tests
