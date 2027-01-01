#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2030,SC2031  # Child-shell code; each test sets its own fixture.
# The linked shell files and commands on a simulated Mac: linking them, starting
# a shell the way Terminal does, and the commands in ~/bin. OSTYPE is what the
# shell files look at, and Bash takes it from the environment.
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

# linked_mac <name>: a Mac whose shell files were linked by the real installer.
linked_mac() {
	make_mac "$1"
	# Apple's stat, which has no -c. The shell files run before any GNU tool.
	cat >"$MAC/bin/stat" <<'SH'
#!/bin/sh
[ "$1 $2" = "-f %Mp%Lp" ] || { echo "stat: illegal option" >&2; exit 1; }
shift 2
[ "$1" != -- ] || shift
printf '0%s\n' "$(/usr/bin/stat -c %a -- "$1")"
SH
	chmod +x "$MAC/bin/stat"
	# Ubuntu's own login message, where these tests run.
	: >"$MAC/home/.hushlogin"
	run_installer dotfiles || return 1
}

# run_installer <components>: the real entry point, without the checkout update.
run_installer() {
	on_mac DOTFILES_COMPONENTS="$1" setsid --wait bash -c '
		export DOTFILES_SOURCE_ONLY=1
		set --
		source "'"$ROOT"'/scripts/install.sh"
		LOG_DIR="$HOME/log"
		dotfiles_repo_gate() { :; }
		main
	' </dev/null >"$MAC/install.log" 2>&1 || {
		cat -- "$MAC/install.log" >&2
		return 1
	}
}

# mac_shell <flags> <code>: Homebrew's Bash as Terminal or an editor starts it.
mac_shell() {
	on_mac HISTFILE=/dev/null TERM=dumb setsid --wait "$MAC/brew/bin/bash" "$1" "$2" </dev/null 2>"$MAC/shell.err"
}

untouched() { [[ ! -s "$FORBIDDEN" ]] || {
	cat "$FORBIDDEN" >&2
	return 1
}; }

test_install_links_and_repeats() (
	make_mac "link install"
	printf 'mine\n' >"$MAC/home/.bashrc"
	ln -s /nonexistent/gone "$MAC/home/.unrelated"
	run_installer dotfiles || return 1
	[[ "$(readlink -f "$MAC/home/.bashrc")" == "$ROOT/bash/.bashrc" ]] || return 1
	[[ "$(readlink -f "$MAC/home/bin/git")" == "$ROOT/bin/bin/git" ]] || return 1
	local backup
	backup="$(sed -n 's/.*Back up existing dotfiles to: //p' "$MAC/install.log")"
	[[ -d "$backup" && "$(<"$backup/.bashrc")" == mine ]] || return 1
	rm -r -- "$backup"
	grep -Fq "Run: exec $MAC/brew/bin/bash -l" "$MAC/install.log" || return 1
	local before
	before="$(<"$MAC/home/.bash_profile")"
	run_installer dotfiles || return 1
	[[ "$(<"$MAC/home/.bash_profile")" == "$before" && -L "$MAC/home/.unrelated" ]] || return 1
	! grep -q 'Back up existing\|configuration changed' "$MAC/install.log" || return 1
	[[ "$(on_mac "$ROOT/bin/bin/dotfiles" status 2>&1)" == *'stow bash bin readline'* ]] && untouched
)

test_a_broken_link_is_reported_and_kept() (
	make_mac broken-link
	ln -s /nonexistent/gone "$MAC/home/.bashrc"
	! run_installer dotfiles 2>/dev/null || return 1
	[[ "$(readlink "$MAC/home/.bashrc")" == /nonexistent/gone && ! -e "$MAC/home/bin" ]] || return 1
	grep -q 'conflict' "$MAC/install.log"
)

test_restow_repairs_links() (
	linked_mac restow || return 1
	rm -- "$MAC/home/bin/ex"
	on_mac "$ROOT/bin/bin/dotfiles" restow >/dev/null || return 1
	[[ "$(readlink -f "$MAC/home/bin/ex")" == "$ROOT/bin/bin/ex" ]] && untouched
)

test_a_login_shell_finds_everything_once() (
	linked_mac "login shell" || return 1
	mkdir -p -- "$MAC/home/.local/bin"
	local output wanted="$MAC/home/.local/bin:$MAC/home/bin:$MAC/brew/bin:"
	output="$(mac_shell -lic 'source ~/.bashrc; printf "PATH=%s\n" "$PATH"; type -P git; declare -F lab-shell')" || return 1
	[[ "$output" == *"$wanted"* && "$output" == *"$MAC/home/bin/git"*lab-shell* ]] || return 1
	output="$(sed -n 's/^PATH=//p' <<<"$output" | tr : '\n')"
	[[ "$(sort <<<"$output")" == "$(sort -u <<<"$output")" ]] || return 1
	# An agent or editor asks a login shell without a terminal.
	[[ "$(mac_shell -lc 'printf %s "$PATH"')" == "$wanted"* ]] || return 1
	! grep -v 'job control\|terminal process group' "$MAC/shell.err" || return 1
	untouched
)

test_the_token_is_read_with_apples_stat() (
	linked_mac token || return 1
	local config="$MAC/home/.config/agentbot" show='printf %s "${GITHUB_MCP_TOKEN:-none}"'
	mkdir -p -- "$config"
	printf 'GITHUB_TOKEN=fixture\n' >"$config/github.env"
	chmod 700 "$config"
	chmod 600 "$config/github.env"
	[[ "$(mac_shell -lic "$show")" == fixture ]] || return 1
	chmod 640 "$config/github.env"
	[[ "$(mac_shell -lic "$show")" == none ]] || return 1
	chmod 600 "$config/github.env"
	chmod 755 "$config"
	[[ "$(mac_shell -lic "$show")" == none ]]
)

test_an_old_bash_is_told_what_to_run() (
	linked_mac old-bash || return 1
	# No Bash 3.2 here: the version check reads a copy with the number replaced.
	local output
	sed 's/BASH_VERSINFO\[0\]/3/' "$ROOT/bash/.bashrc" >"$MAC/old.bashrc"
	output="$(mac_shell -ic "unset -f __dotfiles_prompt; source '$MAC/old.bashrc'; declare -F __dotfiles_prompt || echo stopped")" || return 1
	[[ "$output" == *stopped* ]] && grep -Fq "exec $MAC/brew/bin/bash -l" "$MAC/shell.err"
)

test_an_existing_profile_is_kept() (
	make_mac profile
	printf 'export FROM_PROFILE=1\n' >"$MAC/home/.profile"
	run_installer dotfiles || return 1
	[[ "$(mac_shell -lc 'printf %s "$FROM_PROFILE"')" == 1 ]] || return 1
	[[ "$(<"$MAC/home/.profile")" == 'export FROM_PROFILE=1' ]] || return 1
	# .bash_login wins over .profile, so it is the one a new file would hide.
	make_mac bash-login
	printf 'export FROM=profile\n' >"$MAC/home/.profile"
	printf 'export FROM=login\n' >"$MAC/home/.bash_login"
	run_installer dotfiles || return 1
	[[ "$(mac_shell -lc 'printf %s "$FROM"')" == login ]]
)

test_aliases_name_no_linux_tools() (
	linked_mac aliases || return 1
	local output
	output="$(mac_shell -lic 'alias')" || return 1
	[[ "$output" == *"alias ports='lsof"* && "$output" == *"alias ipinfo='ifconfig'"* ]] || return 1
	! grep -E "'(ss|free|ip) |apt|cleanzone" <<<"$output"
)

test_commands_use_the_mac_programs() (
	linked_mac "bin commands" || return 1
	local tool output
	for tool in open pbcopy; do
		printf '#!/bin/sh\necho "%s $*"\n[ "%s" = open ] || cat\n' "$tool" "$tool" >"$MAC/bin/$tool"
	done
	chmod +x "$MAC/bin/"*
	[[ "$(on_mac "$MAC/home/bin/ex")" == 'open .' && "$(on_mac "$MAC/home/bin/ex" 'a b')" == 'open a b' ]] || return 1
	[[ "$(echo hello | on_mac "$MAC/home/bin/clip")" == $'pbcopy \nhello' ]] || return 1
	printf '#!/bin/sh\necho "$LC_ALL"\n' >"$MAC/bin/pbcopy"
	[[ "$(echo hello | LC_ALL=C on_mac "$MAC/home/bin/clip")" == en_US.UTF-8 ]] || return 1
	# Apple's python3 and git can be stubs that only offer an install dialog.
	rm -- "$MAC/brew/bin/python3" "$MAC/brew/bin/git"
	printf '#!/bin/sh\necho "brew-python $*"\n' >"$MAC/brew/bin/python3"
	printf '#!/bin/sh\necho "brew-git $*"\n' >"$MAC/brew/bin/git"
	chmod +x "$MAC/brew/bin/python3" "$MAC/brew/bin/git"
	for tool in ai-brief cloud-lab; do
		output="$(on_mac "$MAC/home/bin/$tool" x)" || return 1
		[[ "$output" == "brew-python -I $ROOT/scripts/${tool/-/_}.py x" ]] || return 1
	done
	[[ "$(on_mac "$MAC/home/bin/git" status 'a b')" == 'brew-git status a b' ]] || return 1
	rm -- "$MAC/brew/bin/python3"
	! output="$(on_mac "$MAC/home/bin/ai-brief" 2>&1)" || return 1
	[[ "$output" == *'brew install python3'* ]] && untouched
)

test_the_git_wrapper_leaves_an_old_bash() (
	linked_mac git-old-bash || return 1
	sed 's/BASH_VERSINFO\[0\] < 5/${STILL_OLD:-0} == 1/' "$ROOT/bin/bin/git" >"$MAC/git"
	chmod +x "$MAC/git"
	rm -- "$MAC/brew/bin/bash"
	printf '#!/bin/sh\nunset STILL_OLD\nexec /bin/bash "$@"\n' >"$MAC/brew/bin/bash"
	chmod +x "$MAC/brew/bin/bash"
	[[ "$(on_mac STILL_OLD=1 /bin/bash "$MAC/git" --version)" == 'git version'* ]] || return 1
	rm -- "$MAC/brew/bin/bash"
	local output
	# Running plain Git instead would drop the guards without a word.
	! output="$(on_mac STILL_OLD=1 /bin/bash "$MAC/git" --version 2>&1)" || return 1
	[[ "$output" == *'brew install bash'* ]]
)

test_ai_brief_reads_a_repository() (
	linked_mac brief || return 1
	mkdir -p -- "$MAC/repo"
	"$REAL_GIT" -C "$MAC/repo" init -q -b main
	rm -- "$MAC/brew/bin/git"
	printf '#!/bin/sh\necho "$*" >>"%s/git.calls"\nexec %s "$@"\n' "$MAC" "$REAL_GIT" >"$MAC/brew/bin/git"
	chmod +x "$MAC/brew/bin/git"
	HOMEBREW_PREFIX="$MAC/brew" python3 -I -c '
import runpy, sys
sys.platform = "darwin"
module = runpy.run_path(sys.argv[1])
sys.stdout.buffer.write(module["git"]("-C", sys.argv[2], "symbolic-ref", "HEAD"))
' "$ROOT/scripts/ai_brief.py" "$MAC/repo" >"$MAC/branch" || return 1
	[[ "$(<"$MAC/branch")" == refs/heads/main && -s "$MAC/git.calls" ]]
)

# WSL and Linux keep the lookup order they had; only repeats go.
test_linux_path_order_is_unchanged() (
	local home="$TEST_HARNESS_ROOT/linux home" output
	mkdir -p -- "$home/bin" "$home/.local/bin"
	ln -s -- "$ROOT/bash/.bash_aliases" "$home/.bash_aliases"
	output="$(env -i HOME="$home" TERM=dumb HISTFILE=/dev/null PATH="$home/.local/bin:$home/bin:/usr/bin:/bin" \
		bash --noprofile --norc -ic "source '$ROOT/bash/.bashrc'; source '$ROOT/bash/.bashrc'; echo \"\$PATH\"; alias ports aptup" 2>/dev/null)" || return 1
	[[ "$output" == "$home/.asdf/bin:$home/.asdf/shims:$home/.local/bin:$home/bin:/usr/bin:/bin"$'\n'*"ss -tulpen"*'sudo apt update'* ]]
)

check 'a Mac install links the shell files, keeps the old ones and repeats cleanly' test_install_links_and_repeats
check 'a broken link is reported and kept' test_a_broken_link_is_reported_and_kept
check 'restow repairs links on a Mac' test_restow_repairs_links
check 'a Mac login shell finds Homebrew and the user commands, once each' test_a_login_shell_finds_everything_once
check 'the saved token is read with Apple stat, and only when private' test_the_token_is_read_with_apples_stat
check 'an old Bash stops early and names the one to run' test_an_old_bash_is_told_what_to_run
check 'an existing profile still runs' test_an_existing_profile_is_kept
check 'Mac aliases name no Linux tools' test_aliases_name_no_linux_tools
check 'the linked commands use Mac programs' test_commands_use_the_mac_programs
check 'the Git wrapper never drops its guards for an old Bash' test_the_git_wrapper_leaves_an_old_bash
check 'ai-brief uses the Homebrew Git' test_ai_brief_reads_a_repository
check 'the Linux lookup order is unchanged and has no repeats' test_linux_path_order_is_unchanged

finish_tests
