# shellcheck shell=bash
# shellcheck disable=SC2034  # MAC and FORBIDDEN are read by the test files.
# A simulated Mac: stubbed system answers, a fixture Homebrew prefix and a log
# of every program a Mac run must never start. It proves which route is taken,
# not that any of it runs on a Mac.

REAL_GIT="${DOTFILES_REAL_GIT:-/usr/bin/git}"

# The host's programs without its Docker, so these tests can never reach real
# containers, and without tools whose absence they check.
mac_system_tools() {
	MAC_SYSTEM="$TEST_HARNESS_ROOT/mac-system-tools"
	[[ ! -d "$MAC_SYSTEM" ]] || return 0
	mkdir -p -- "$MAC_SYSTEM"
	ln -s -- /usr/bin/* "$MAC_SYSTEM/"
	rm -f -- "$MAC_SYSTEM"/{docker,docker-compose,colima,limactl,podman,pwsh,obsidian}
}

# make_mac <name> [machine] [translated]: MAC holds bin/ (the system PATH),
# brew/ (the Homebrew prefix) and home/. FORBIDDEN logs every call to a program
# a Mac run must never make.
make_mac() {
	mac_system_tools
	MAC="$TEST_HARNESS_ROOT/$1 mac"
	FORBIDDEN="$MAC/forbidden.log"
	local tool
	mkdir -p -- "$MAC/bin" "$MAC/home" "$MAC/brew/bin" \
		"$MAC/brew/opt/coreutils/libexec/gnubin" "$MAC/brew/opt/grep/libexec/gnubin"
	: >"$FORBIDDEN"
	cat >"$MAC/bin/uname" <<SH
#!/bin/sh
case "\$1" in -s) echo Darwin ;; -m) echo ${2:-arm64} ;; -r) echo 27.1.0 ;; esac
SH
	cat >"$MAC/bin/sysctl" <<SH
#!/bin/sh
echo ${3:-0}
SH
	for tool in apt-get apt dpkg-query sudo wslpath explorer.exe powershell.exe; do
		printf '#!/bin/sh\necho "%s $*" >>"%s"\nexit 1\n' "$tool" "$FORBIDDEN" >"$MAC/bin/$tool"
	done
	mkdir -p -- "$MAC/state"
	: | tee "$MAC/state/"{installed,outdated,pinned,broken,calls} >/dev/null
	sed "s#@STATE@#$MAC/state#" >"$MAC/brew/bin/brew" <<'SH'
#!/bin/sh
# Keeps its state in files. A name in "broken" fails the whole request, as an
# unknown formula does; a file called offline fails update, install and upgrade;
# one called refused fails every command.
state="@STATE@"
echo "$*" >>"$state/calls"
[ ! -e "$state/refused" ] || { echo "Error: Permission denied" >&2; exit 1; }
command="$1 $2 $3"
case "$command" in
"list --formula -1") cat "$state/installed"; exit ;;
"list --formula --pinned") cat "$state/pinned"; exit ;;
"install --cask obsidian")
	[ ! -e "$state/offline" ] || { echo "Error: could not resolve host" >&2; exit 1; }
	mkdir -p "$DOTFILES_MAC_APPLICATIONS/Obsidian.app/Contents"; exit ;;
"outdated --formula --quiet")
	shift 3; found=0
	for name; do if grep -Fxq "$name" "$state/outdated"; then echo "$name"; found=1; fi; done
	exit "$found" ;;
esac
[ ! -e "$state/offline" ] || { echo "Error: could not resolve host" >&2; exit 1; }
[ "$HOMEBREW_NO_AUTO_UPDATE$HOMEBREW_NO_INSTALL_UPGRADE$HOMEBREW_NO_INSTALL_CLEANUP" = 111 ] || exit 90
case "$1 $2" in
"update --quiet") exit 0 ;;
"install --formula")
	shift 2
	for name; do if grep -Fxq "$name" "$state/broken"; then echo "Error: No available formula: $name" >&2; exit 1; fi; done
	for name; do
		echo "$name" >>"$state/installed"
		# A test can say what a package puts beside brew.
		[ ! -e "$state/provides/$name" ] || cp "$state/provides/$name" "${0%/*}/"
	done ;;
"upgrade --formula")
	shift 2
	for name; do grep -Fxv "$name" "$state/outdated" >"$state/next"; mv "$state/next" "$state/outdated"; done ;;
*) echo "unexpected: $*" >&2; exit 91 ;;
esac
SH
	for tool in bash git python3 flock stow; do ln -s -- "$(command -v "$tool")" "$MAC/brew/bin/$tool"; done
	ln -sf -- "$REAL_GIT" "$MAC/brew/bin/git"
	printf '#!/bin/sh\necho gnu\n' >"$MAC/brew/opt/coreutils/libexec/gnubin/fixture-gnu"
	chmod +x -- "$MAC"/bin/* "$MAC/brew/bin/brew" "$MAC/brew/opt/coreutils/libexec/gnubin/fixture-gnu"
}

# on_mac [NAME=value...] command...: the inherited PATH has no Homebrew.
on_mac() {
	env -u WSL_DISTRO_NAME -u WSL_INTEROP -u DOTFILES_SHARED_LIB -u DOTFILES_SHARED_ROOT \
		-u NVM_DIR -u ASDF_DIR -u ASDF_DATA_DIR -u GITHUB_TOKEN -u GITHUB_MCP_TOKEN -u GITLAB_MCP_READ_TOKEN \
		-u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME -u XDG_CACHE_HOME OSTYPE=darwin25 \
		PATH="$MAC/bin:$MAC_SYSTEM" HOME="$MAC/home" NO_COLOR=1 HOMEBREW_PREFIX="$MAC/brew" \
		DOTFILES_SHARED_DIR="$DOTFILES_SHARED_ROOT" GIT_CONFIG_NOSYSTEM=1 "$@"
}

home_is_empty() { [[ -z "$(find "$MAC/home" -mindepth 1 -print -quit)" ]]; }
