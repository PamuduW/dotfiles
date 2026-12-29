#!/usr/bin/env bash
# Fresh-machine bootstrap.
#
#   curl -fsSL https://raw.githubusercontent.com/PamuduW/dotfiles/main/bootstrap.sh | bash
#
# This script is fetched and run before either repository exists, so it stays
# self-contained and deliberately small: preflight, ask what to install, install
# git if it is missing, obtain the repositories (including the shared library
# both installers load from), then hand off to the installers
# that already live in them. It contains no component logic, no agent
# configuration, and delegates optional GitHub token setup to the shared token
# screen. Its only direct system installation is Git, and only on Debian or
# Ubuntu: on a Mac it installs nothing and names the commands to run.
#
# A Mac starts this in Bash 3.2, which must be able to parse the whole file.
#
# Documented in docs/installation.md.
set -euo pipefail

DOTFILES_URL="${BOOTSTRAP_DOTFILES_URL:-https://github.com/PamuduW/dotfiles}"
AGENTBOT_URL="${BOOTSTRAP_AGENTBOT_URL:-https://github.com/PamuduW/agentbot}"
SHARED_URL="${BOOTSTRAP_SHARED_URL:-https://github.com/PamuduW/dotfiles-shared}"
DOTFILES_DIR="${BOOTSTRAP_DOTFILES_DIR:-$HOME/dotfiles}"
AGENTBOT_DIR="${BOOTSTRAP_AGENTBOT_DIR:-$HOME/agentbot}"
# Both installers resolve this as a sibling of their own checkout, so it shares
# the parent with them.
SHARED_DIR="${BOOTSTRAP_SHARED_DIR:-$HOME/dotfiles-shared}"
# `dotfiles full-update` resolves Agentbot as the sibling of the Dotfiles
# checkout, so the two destinations must share a parent.
BOOTSTRAP_SELECTION="${BOOTSTRAP_SELECTION:-}"
WANT_DOTFILES=0
WANT_AGENTBOT=0
SELECTION=1

_bold=''
_reset=''
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
	_bold=$'\033[1m'
	_reset=$'\033[0m'
fi

msg() { printf '%s\n' "$*"; }
# Two spaces, the edge the installer, the update run and this script's own
# summary rows all print at.
step() { printf '\n  %s==> %s%s\n' "$_bold" "$*" "$_reset"; }
err() { printf '  Error: %s\n' "$*" >&2; }

# Recorded for the closing summary so the operator sees one honest list.
SUMMARY=()
record() { SUMMARY+=("$1"); }

# Wall-clock, so "how long did that take" is answered by the run rather than by
# subtracting log timestamps afterwards. The start is an epoch carried across a
# restart: `exec` resets SECONDS, which would have reported only the time since
# the last restart as though it were the whole run.
# The bash builtin rather than date(1): preflight reports a stripped PATH as a
# missing-prerequisite list, and a clock that forks would die before it could.
now_epoch() { printf '%(%s)T\n' -1 2>/dev/null || printf '0\n'; }
RUN_STARTED_EPOCH="${BOOTSTRAP_RUN_STARTED_EPOCH:-$(now_epoch)}"
PHASE_STARTED="${SECONDS}"

format_duration() {
	local total="$1"
	printf '%dm %02ds' "$((total / 60))" "$((total % 60))"
}

clock_time() { printf '%(%H:%M:%S)T\n' "$1" 2>/dev/null || printf '??:??:??\n'; }

# Close the current phase, record it with its duration, and start the next.
record_phase() {
	local label="$1" elapsed=$((SECONDS - PHASE_STARTED))
	PHASE_STARTED="$SECONDS"
	record "$(printf '%-9s %s' "$(format_duration "$elapsed")" "$label")"
}

has() { command -v "$1" >/dev/null 2>&1; }

# `curl ... | bash` makes stdin the pipe, so `-t 0` is false even though the
# operator is sitting at a terminal. That is the documented way to run this
# script, so ask whether the controlling terminal can be opened instead -- it is
# what the prompts actually read from.
interactive() {
	(exec 3</dev/tty) 2>/dev/null
}

# Answers are returned in ANSWER rather than on stdout: command substitution
# would run this in a subshell, and the scripted-answer cursor below has to
# survive between prompts.
ANSWER=''
_answer_index=0

ask() {
	local prompt="$1" default="$2" reply=''
	if [[ -n "${BOOTSTRAP_ANSWERS+x}" ]]; then
		# Test and automation seam: newline-separated answers, consumed in
		# order. An exhausted or blank entry falls back to the default.
		local -a scripted=()
		mapfile -t scripted <<<"$BOOTSTRAP_ANSWERS"
		reply="${scripted[$_answer_index]:-}"
		_answer_index=$((_answer_index + 1))
	elif interactive; then
		read -r -p "$prompt" reply </dev/tty || reply=''
	fi
	ANSWER="${reply:-$default}"
}

# --- macOS ---------------------------------------------------------------------

is_macos() { [[ "$(uname -s 2>/dev/null)" == Darwin ]]; }

# Reach a modern Bash with working Git and Python, or stop with nothing written.
# macos_session.sh in the shared library does the same for the installers; this
# copy exists because that file has not been cloned yet. Homebrew's directory is
# inspected rather than PATH, since Apple's own git and python3 can be
# placeholders that open an install dialog.
prepare_macos() {
	local prefix="${BOOTSTRAP_MACOS_PREFIX:-/opt/homebrew}" missing='' script="${BASH_SOURCE[0]:-}"
	if [[ "$(uname -m)" != arm64 ]]; then
		if [[ "$(PATH="$PATH:/usr/sbin" sysctl -n sysctl.proc_translated 2>/dev/null)" == 1 ]]; then
			err 'this shell runs under Rosetta. Start a native one, then rerun: arch -arm64 bash'
		else
			err 'only Apple Silicon Macs are supported.'
		fi
		return 1
	fi
	[[ -x "${HOMEBREW_PREFIX:-}/bin/brew" ]] && prefix="$HOMEBREW_PREFIX"

	[[ -x "$prefix/bin/bash" ]] || missing="$missing bash"
	[[ -d "$prefix/opt/coreutils/libexec/gnubin" ]] || missing="$missing coreutils"
	[[ -x "$prefix/bin/flock" ]] || missing="$missing flock"
	[[ -x "$prefix/bin/git" ]] || missing="$missing git"
	[[ -d "$prefix/opt/grep/libexec/gnubin" ]] || missing="$missing grep"
	[[ -x "$prefix/bin/python3" ]] || missing="$missing python3"
	if [[ ! -x "$prefix/bin/brew" ]]; then
		err 'Homebrew is required. Install it from https://brew.sh, then run:'
		printf '    %s/bin/brew install%s\n' "$prefix" "$missing" >&2
		return 1
	fi
	if [[ -n "$missing" ]]; then
		err 'some required Homebrew packages are missing. Run this, then rerun:'
		printf '    %s/bin/brew install%s\n' "$prefix" "$missing" >&2
		return 1
	fi

	if ((${BOOTSTRAP_BASH_MAJOR:-${BASH_VERSINFO[0]}} < 5)); then
		if [[ -n "${_BOOTSTRAP_BASH_RESTARTED:-}" ]]; then
			err "$prefix/bin/bash is still older than 5. Run: $prefix/bin/brew upgrade bash"
			return 1
		fi
		# Piped in, there is no file to start again.
		if [[ ! -f "$script" ]]; then
			err 'this Bash is too old. Rerun with the one from Homebrew:'
			printf '    curl -fsSL %s | %s/bin/bash\n' \
				'https://raw.githubusercontent.com/PamuduW/dotfiles/main/bootstrap.sh' "$prefix" >&2
			return 1
		fi
		_BOOTSTRAP_BASH_RESTARTED=1 BOOTSTRAP_BASH_MAJOR='' exec "$prefix/bin/bash" "$script"
	fi
	unset _BOOTSTRAP_BASH_RESTARTED
	# Without the GNU names: the installers add those for themselves.
	PATH="$prefix/bin:$PATH"
	export PATH
}

# --- preflight ---------------------------------------------------------------

preflight() {
	local missing=()
	step 'Preflight'
	if ! is_macos && ! { [[ -r /etc/os-release ]] && grep -qiE 'debian|ubuntu' /etc/os-release; }; then
		missing+=('a Debian or Ubuntu userland (this setup targets WSL Ubuntu)')
	fi
	has curl || missing+=('curl')
	[[ -w "$HOME" ]] || missing+=("a writable HOME (found $HOME)")
	if ! has git; then
		has sudo || missing+=('git, and sudo to install it')
		has apt-get || missing+=('git, and apt-get to install it')
	fi
	# Report every problem at once. Failing on the first one turns a single fix
	# into a sequence of reruns.
	if ((${#missing[@]} > 0)); then
		err 'this machine is not ready:'
		printf '  - %s\n' "${missing[@]}" >&2
		return 1
	fi
	msg '  Environment looks usable.'
}

# --- selection ---------------------------------------------------------------

choose_targets() {
	local choice
	if [[ -n "$BOOTSTRAP_SELECTION" ]]; then
		choice="$BOOTSTRAP_SELECTION"
	else
		step 'What should this machine get?'
		msg ''
		msg '  1) Dotfiles and Agentbot   (recommended)'
		msg '  2) Dotfiles only'
		msg '  3) Agentbot only'
		msg ''
		ask '  Choice [1]: ' 1
		choice="$ANSWER"
	fi
	SELECTION="${choice:-1}"
	case "$choice" in
	1 | '') WANT_DOTFILES=1 WANT_AGENTBOT=1 SELECTION=1 ;;
	2) WANT_DOTFILES=1 WANT_AGENTBOT=0 ;;
	3) WANT_DOTFILES=0 WANT_AGENTBOT=1 ;;
	*)
		err "unknown choice: $choice (expected 1, 2, or 3)"
		return 1
		;;
	esac
}

# --- repository acquisition --------------------------------------------------

# Accept every spelling of the same GitHub repository.
remote_matches() {
	local remote="$1" url="$2" path
	path="${url#https://github.com/}"
	path="${path%.git}"
	local -a accepted=(
		# The configured URL always matches itself, whatever form it takes.
		"$url" "${url%.git}" "${url%.git}.git"
		"https://github.com/${path}" "https://github.com/${path}.git"
		"git@github.com:${path}" "git@github.com:${path}.git"
		"ssh://git@github.com/${path}" "ssh://git@github.com/${path}.git"
	)
	local candidate
	for candidate in "${accepted[@]}"; do
		[[ "$remote" == "$candidate" ]] && return 0
	done
	return 1
}

# Never deletes, moves, or renames anything: an unexpected destination stops the
# run and is reported, so a rerun after a fix always makes progress.
obtain_repo() {
	local url="$1" dest="$2" label="$3" remote status
	if [[ ! -e "$dest" ]]; then
		step "Clone $label into $dest"
		GIT_TERMINAL_PROMPT=0 git clone "$url" "$dest" || {
			err "could not clone $label from $url"
			return 1
		}
		record "cloned   $label -> $dest"
		return 0
	fi
	if [[ ! -d "$dest/.git" ]]; then
		err "$dest already exists and is not a Git repository. Move it aside, then rerun."
		return 1
	fi
	if ! remote="$(git -C "$dest" remote get-url origin 2>/dev/null)"; then
		err "$dest has no origin remote. Inspect it, then rerun."
		return 1
	fi
	if ! remote_matches "$remote" "$url"; then
		err "$dest points at $remote, not $url. Inspect it, then rerun."
		return 1
	fi
	if ! status="$(git -C "$dest" status --porcelain)"; then
		err "could not inspect local changes in $dest. Inspect it, then rerun."
		return 1
	fi
	if [[ -n "$status" ]]; then
		err "$dest has uncommitted changes. Commit or stash them, then rerun."
		git -C "$dest" status --short >&2
		return 1
	fi
	msg "  Reusing the existing $label checkout at $dest."
	record "adopted  $label -> $dest"
}

ensure_git() {
	has git && return 0
	# Shared helpers have not been cloned yet, so guard this first APT call
	# here as well as the downstream install and update entrypoints.
	local sudo_version
	sudo_version="$(sudo --version 2>/dev/null || true)"
	if [[ "$sudo_version" == *sudo-rs* ]]; then
		err 'sudo-rs can leave APT child processes stopped; cannot install Git.'
		msg '  Check whether traditional sudo is available: sudo update-alternatives --list sudo'
		msg '  If /usr/bin/sudo.ws is listed, select it manually, then rerun:'
		msg '    sudo update-alternatives --set sudo /usr/bin/sudo.ws'
		return 1
	fi
	step 'Install git'
	sudo apt-get update -qq || {
		err 'apt-get update failed; cannot install git'
		return 1
	}
	sudo apt-get -o DPkg::Lock::Timeout=600 install -y git || {
		err 'could not install git'
		return 1
	}
	record 'installed git'
}

# Reuse the same private store and validation screen as Dotfiles and Agentbot.
# Run before either installer makes release API requests; their existing
# download helpers read the saved token immediately, including after a restart.
prepare_github_token() (
	local shared_lib="$SHARED_DIR/scripts/lib/shared" token="${GITHUB_TOKEN:-}"
	# shellcheck source=/dev/null
	source "$shared_lib/github_token.sh"
	if github_token_is_valid "$token"; then
		msg '  Using the GitHub token from the environment.'
		return 0
	fi
	github_token_read token
	if [[ -n "$token" ]]; then
		msg '  Using the saved GitHub token.'
		return 0
	fi
	if ! interactive; then
		msg '  No GitHub token configured; downloads use the unauthenticated rate limit.'
		return 0
	fi

	# shellcheck source=/dev/null
	source "$shared_lib/tui/menu_render.sh"
	# shellcheck source=/dev/null
	source "$shared_lib/tui/ui.sh"
	# shellcheck source=/dev/null
	source "$shared_lib/github_token_menu.sh"
	ui_init_colors
	step 'Configure optional GitHub API access before installation'
	msg '  Save a read-only token to raise GitHub API rate limits, or choose q to skip.'
	GITHUB_TOKEN_MENU_ROOT=Bootstrap github_token_menu || return $?
	github_token_read token
	if [[ -n "$token" ]]; then
		msg '  Saved GitHub token is ready for this run.'
	else
		msg '  No GitHub token saved; downloads use the unauthenticated rate limit.'
	fi
)

# --- handoff -----------------------------------------------------------------

# Make what Dotfiles just installed reachable in this shell.
#
# The Dotfiles run installs Node through nvm and puts several tools in
# ~/.local/bin, but the shell running bootstrap started before any of that
# existed -- which is exactly what "Open a new terminal, or run: source
# ~/.bashrc" is about. Without this, the Agentbot phase refused to run because
# `node` was not on PATH, moments after Dotfiles reported installing it.
load_dotfiles_environment() {
	[[ -d "$HOME/.local/bin" ]] && PATH="$HOME/.local/bin:$PATH"
	export PATH
	local nvm_script="${NVM_DIR:-$HOME/.nvm}/nvm.sh"
	if [[ -s "$nvm_script" ]]; then
		# nvm's script is not written for `set -eu`; it must not take the run down.
		set +eu
		# shellcheck disable=SC1090  # Runtime path, present only after install.
		. "$nvm_script" >/dev/null 2>&1 || true
		set -eu
	fi
}

agentbot_prerequisites() {
	# Agentbot's installer needs these, and Dotfiles is what provides them. Name
	# the component rather than the binary so the fix is obvious.
	local missing=()
	if is_macos; then
		# Agentbot puts its Python packages in its own environment, and
		# prepare_macos already found Python.
		has node && has npx && return 0
		err 'Agentbot needs Node.js. Install it with "brew install node" or your own version manager, then rerun.'
		return 1
	fi
	has python3 || missing+=('python3 (Dotfiles component: python)')
	python3 -c 'import yaml' >/dev/null 2>&1 || missing+=('PyYAML (Dotfiles component: python)')
	has node || missing+=('node (Dotfiles component: nodejs)')
	has npx || missing+=('npx (Dotfiles component: nodejs)')
	((${#missing[@]} == 0)) && return 0
	err 'Agentbot cannot be installed yet; these are missing:'
	printf '  - %s\n' "${missing[@]}" >&2
	if ((WANT_DOTFILES == 1)); then
		err "Open a new shell and run $AGENTBOT_DIR/install.sh install."
	else
		err 'Rerun and choose "Dotfiles and Agentbot" so Dotfiles installs them first.'
	fi
	return 1
}

# Both installers return 2 to mean "the checkout moved forward, so stop and
# rerun from the new state". That is a normal outcome, not a failure: it is how
# an adopted checkout catches up. Restart from the updated script rather than
# reporting a failure the operator would have to interpret.
restart_after_repository_update() {
	local what="$1"
	# Tracked per repository, not once for the run: Dotfiles and Agentbot can
	# each legitimately be behind, and a single flag made the second one look
	# like a loop and stopped the setup one step from finishing. Each may
	# restart once, so the run is still bounded.
	if [[ " ${BOOTSTRAP_RESTARTED:-} " == *" $what "* ]]; then
		err "$what updated its checkout again after a restart; stopping to avoid a loop."
		err "Rerun $DOTFILES_DIR/bootstrap.sh when ready."
		return 1
	fi
	if [[ ! -x "$DOTFILES_DIR/bootstrap.sh" ]]; then
		# A checkout old enough to predate this script cannot be restarted into.
		err "$what updated its checkout, but $DOTFILES_DIR/bootstrap.sh is not there."
		err 'Rerun the one-line install; the updated checkout now provides it.'
		return 1
	fi
	msg ''
	msg "  $what updated its checkout. Restarting from the updated script."
	BOOTSTRAP_RESTARTED="${BOOTSTRAP_RESTARTED:-} $what" \
		BOOTSTRAP_SELECTION="$SELECTION" \
		BOOTSTRAP_RUN_STARTED_EPOCH="$RUN_STARTED_EPOCH" \
		exec "$DOTFILES_DIR/bootstrap.sh"
}

# The Dotfiles installer returns 4 when it finished but some components need
# attention. That is a report, not a reason to abandon the rest of the setup:
# the remaining phases are independent, and the component summary already said
# what went wrong.
DOTFILES_INSTALL_PARTIAL_RC=4

# The same report from the update half: its steps ran and some of them failed.
# A GitHub download that came back 401 is not a reason to skip the Agentbot
# phase this script sequences after it.
DOTFILES_UPDATE_PARTIAL_RC=4

run_dotfiles() {
	local rc=0
	step 'Install Dotfiles'
	msg '  The component menu opens next. Nothing outside it is selected for you.'
	# Pre-authorize the checkout update: the plan was already confirmed, and a
	# moved checkout restarts this script rather than proceeding blindly.
	DOTFILES_REPO_UPDATE_ASSUME_YES=1 "$DOTFILES_DIR/install.sh" --install || rc=$?
	if ((rc == 2)); then
		restart_after_repository_update Dotfiles
		return 1
	fi
	if ((rc == DOTFILES_INSTALL_PARTIAL_RC)); then
		record_phase 'dotfiles install (some components need attention)'
	elif ((rc != 0)); then
		record 'FAILED   dotfiles install'
		return 1
	else
		record_phase 'dotfiles install'
	fi

	load_dotfiles_environment

	# Always update straight after install, before anything moves on. Never
	# full-update: that asserts the Agentbot sibling and delegates to
	# `agentbot full`, so it fails on a Dotfiles-only machine and duplicates the
	# Agentbot phase this script already sequences.
	step 'Update Dotfiles'
	# --yes: the operator approved this run at the plan, and a bootstrap has no
	# second prompt to spend. Without it the update reported the pending apt and
	# npm upgrades and applied none of them.
	rc=0
	"$DOTFILES_DIR/bin/bin/dotfiles" update --yes || rc=$?
	if ((rc == DOTFILES_UPDATE_PARTIAL_RC)); then
		record_phase 'dotfiles update (some steps need attention)'
	elif ((rc != 0)); then
		record 'FAILED   dotfiles update'
		return 1
	else
		record_phase 'dotfiles update'
	fi
}

# The operator backed out of Agentbot's component selector.
AGENTBOT_INSTALL_CANCELLED_RC=4
AGENTBOT_DECLINED=0

run_agentbot() {
	local rc=0 selection_file components='' update_rc=0
	load_dotfiles_environment
	agentbot_prerequisites || return 1
	step 'Install Agentbot'
	# The selector is Agentbot's, so its choice comes back through this file and
	# goes to the update below; otherwise the update configures every component,
	# including the ones the operator just deselected (Review 2, answer 1).
	selection_file="$(mktemp)" || return 1
	export AGENTBOT_INSTALL_SELECTION_FILE="$selection_file"
	# An operator who is watching gets Agentbot's component selector, the same
	# choice Dotfiles offers, rather than an all-or-nothing install.
	if interactive; then
		# `install --menu`, not a bare launcher call: bare opens Agentbot's main
		# menu, so this step handed the operator Check Status, Prune Skills and
		# Quit instead of installing, and recorded whatever they did as
		# "agentbot install".
		# The Doctor table waits for the health check that ends the run.
		AGENTBOT_INSTALL_SHOW_DOCTOR=0 AGENTBOT_INSTALL_CONFIRM=yes \
			"$AGENTBOT_DIR/bin/agentbot" install --menu || rc=$?
	else
		AGENTBOT_INSTALL_SHOW_DOCTOR=0 AGENTBOT_INSTALL_CONFIRM=yes \
			"$AGENTBOT_DIR/install.sh" install || rc=$?
	fi
	unset AGENTBOT_INSTALL_SELECTION_FILE
	if [[ -s "$selection_file" ]]; then
		components="$(paste -sd, "$selection_file")"
	fi
	rm -f -- "$selection_file"
	if ((rc == 2)); then
		restart_after_repository_update Agentbot
		return 1
	fi
	# The operator backed out of the selector: nothing installed, nothing
	# broken. The update would configure every component anyway, so it is
	# skipped too, with the memory and health steps that follow it.
	if ((rc == AGENTBOT_INSTALL_CANCELLED_RC)); then
		record 'SKIPPED   agentbot install and update (cancelled at the selector)'
		AGENTBOT_DECLINED=1
		return 0
	elif ((rc != 0)); then
		record 'FAILED   agentbot install'
		return 1
	else
		record_phase 'agentbot install'
	fi
	step 'Update Agentbot'
	# --yes for the same reason as the Dotfiles update: the plan was the
	# confirmation. Without it a plan needing one ended as a preview, recorded
	# as done.
	# An Agentbot that predates the contract writes no file, and the update
	# stays unscoped, as it always was.
	if [[ -n "$components" ]]; then
		AGENTBOT_INSTALL_CONFIRM=yes "$AGENTBOT_DIR/install.sh" update --yes \
			--components "$components" || update_rc=$?
	else
		AGENTBOT_INSTALL_CONFIRM=yes "$AGENTBOT_DIR/install.sh" update --yes || update_rc=$?
	fi
	if ((update_rc != 0)); then
		record 'FAILED   agentbot update'
		return 1
	fi
	record_phase 'agentbot update'
}

# --- GitHub SSH for memory ----------------------------------------------------

memory_ssh_terminal() { "$@" </dev/tty; }

memory_ssh_trust_github() {
	local directory="$HOME/.ssh" known="$HOME/.ssh/known_hosts"
	if [[ -L "$directory" || -L "$known" || (-e "$directory" && ! -O "$directory") || (-e "$known" && ! -O "$known") ]]; then
		err 'SSH paths are symlinks or owned by another user; configure GitHub SSH manually.'
		return 1
	fi
	if [[ -f "$known" ]] && ssh-keygen -F github.com -f "$known" >/dev/null; then
		return 0
	fi
	# Published by GitHub over HTTPS, not learned from an unauthenticated scan:
	# https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints
	msg '  GitHub host fingerprint: SHA256:+DiY3wvvV6TuJJhbpZisF/zLDA0zPMSvHdkr4UvCOqU (Ed25519)'
	ask '  Trust this published GitHub host key? [Y/n]: ' y
	case "$ANSWER" in y | Y | yes | YES) ;; *) return 1 ;; esac
	(
		umask 077
		mkdir -p -- "$directory"
	) || return 1
	chmod 700 "$directory" || return 1
	# Append only: an existing host key or revocation is never removed.
	(
		umask 077
		printf '\ngithub.com ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIOMqqnkVzrm0SdG6UOoqKLsabgH5C9okWi0dh2l9GKJl\n' >>"$known"
	) || return 1
}

# GitHub's successful greeting exits 1 because it provides no shell.
# Return 2 for transport/host failures, so they never trigger key creation.
memory_ssh_check() {
	local output rc=0
	local -a identity=()
	if [[ -n "${MEMORY_SSH_IDENTITY:-}" ]]; then
		identity=(-i "$MEMORY_SSH_IDENTITY" -o IdentitiesOnly=yes)
		[[ -z "${SSH_AUTH_SOCK:-}" ]] || identity+=(-o IdentityAgent=SSH_AUTH_SOCK)
	fi
	output="$(LC_ALL=C ssh -T -o BatchMode=yes -o StrictHostKeyChecking=yes \
		-o ConnectTimeout=10 -o ConnectionAttempts=1 "${identity[@]}" git@github.com 2>&1)" || rc=$?
	if ((rc == 1)) && [[ "$output" == *"You've successfully authenticated"* ]]; then
		msg "  $output"
		return 0
	fi
	[[ "$output" == *'Permission denied (publickey)'* ]] && return 1
	err "GitHub SSH connection failed: $output"
	return 2
}

memory_ssh_load_key() {
	local key="$1" rc=0 agent
	ssh-add -l >/dev/null 2>&1 || rc=$?
	if ((rc == 2)); then
		# Read only the two assignments; do not evaluate a program's shell text.
		agent="$(ssh-agent -s)" || return 1
		SSH_AUTH_SOCK="$(printf '%s\n' "$agent" | sed -n 's/^SSH_AUTH_SOCK=\([^;]*\);.*/\1/p')"
		SSH_AGENT_PID="$(printf '%s\n' "$agent" | sed -n 's/^SSH_AGENT_PID=\([0-9]*\);.*/\1/p')"
		[[ -n "$SSH_AUTH_SOCK" && "$SSH_AGENT_PID" =~ ^[0-9]+$ ]] || return 1
		export SSH_AUTH_SOCK SSH_AGENT_PID
	elif ((rc != 0 && rc != 1)); then
		return 1
	fi
	memory_ssh_terminal ssh-add "$key"
}

memory_ssh_public_key() {
	local key="$1" kind material rest public
	if [[ -f "$key.pub" && ! -L "$key.pub" ]]; then
		IFS= read -r public <"$key.pub" || return 1
	elif [[ ! -e "$key.pub" && ! -L "$key.pub" ]]; then
		public="$(memory_ssh_terminal ssh-keygen -y -f "$key")" || return 1
	else
		return 1
	fi
	read -r kind material rest <<<"$public" || return 1
	case "$kind" in ssh-ed25519 | ssh-rsa | ecdsa-sha2-nistp* | sk-ssh-ed25519@openssh.com | sk-ecdsa-sha2-nistp256@openssh.com) ;; *) return 1 ;; esac
	[[ "$material" =~ ^[A-Za-z0-9+/=]+$ ]] || return 1
	ssh-keygen -lf /dev/stdin <<<"$kind $material" >/dev/null || return 1
	msg '  Add this PUBLIC key at https://github.com/settings/ssh/new (Authentication Key):'
	printf '\n%s %s\n\n' "$kind" "$material"
}

prepare_memory_github_ssh() {
	local command rc=0 key='' candidate field filename comment attempt suffix=0
	MEMORY_SSH_IDENTITY=''
	step 'GitHub SSH access'
	for command in ssh ssh-keygen ssh-agent ssh-add; do
		if ! has "$command"; then
			err "Missing $command; install openssh-client and retry memory setup."
			return 1
		fi
	done
	if [[ -z "${BOOTSTRAP_ANSWERS+x}" ]] && ! interactive; then
		# An unattended run can use working SSH, but must not silently trust a
		# host, create an unencrypted identity, or wait for account registration.
		memory_ssh_check
		return $?
	fi
	memory_ssh_trust_github || return 1
	memory_ssh_check || rc=$?
	((rc == 0)) && return 0
	((rc == 1)) || return 1
	while read -r field candidate; do
		[[ "$field" == identityfile ]] || continue
		case "$candidate" in
		\~/*) candidate="$HOME/${candidate:2}" ;;
		'%d/'*) candidate="$HOME/${candidate#%d/}" ;;
		esac
		if [[ -f "$candidate" && ! -L "$candidate" && -O "$candidate" ]]; then
			key="$candidate"
			break
		fi
	done < <(ssh -G git@github.com 2>/dev/null)
	for candidate in "$HOME/.ssh/id_ed25519" "$HOME/.ssh/id_ecdsa" "$HOME/.ssh/id_rsa" "$HOME"/.ssh/*.pub; do
		[[ -z "$key" ]] || break
		[[ "$candidate" == *.pub ]] && candidate="${candidate%.pub}"
		if [[ -f "$candidate" && ! -L "$candidate" && -O "$candidate" ]]; then
			key="$candidate"
			break
		fi
	done
	if [[ -n "$key" ]]; then
		msg "  Existing SSH key: $key"
		msg '  1) Reuse an existing key and add its public key to GitHub'
		msg '  2) Create a new Ed25519 key'
		msg '  3) Skip memory setup'
		ask '  Choice [1]: ' 1
		case "$ANSWER" in
		1)
			ask "  Private key to reuse [$key]: " "$key"
			key="$ANSWER"
			[[ -f "$key" && ! -L "$key" && -O "$key" ]] || return 1
			;;
		2) key='' ;;
		*) return 1 ;;
		esac
	else
		ask '  No local SSH key found. Create an Ed25519 key? [Y/n]: ' y
		case "$ANSWER" in y | Y | yes | YES) ;; *) return 1 ;; esac
	fi
	if [[ -z "$key" ]]; then
		filename=id_ed25519
		while [[ -e "$HOME/.ssh/$filename" || -L "$HOME/.ssh/$filename" || -e "$HOME/.ssh/$filename.pub" || -L "$HOME/.ssh/$filename.pub" ]]; do
			suffix=$((suffix + 1))
			filename="id_ed25519_github_$suffix"
		done
		ask "  New key filename [$filename]: " "$filename"
		filename="$ANSWER"
		[[ "$filename" =~ ^[A-Za-z0-9_-][A-Za-z0-9._-]*$ ]] || return 1
		key="$HOME/.ssh/$filename"
		if [[ -e "$key" || -L "$key" || -e "$key.pub" || -L "$key.pub" ]]; then
			err 'That key filename is already in use; existing keys are never overwritten.'
			return 1
		fi
		comment="$(git config --get user.email 2>/dev/null || true)"
		msg '  OpenSSH will ask for a passphrase. It is read directly from your terminal.'
		memory_ssh_terminal ssh-keygen -t ed25519 -C "${comment:-github}" -f "$key" || return 1
	fi
	memory_ssh_load_key "$key" || return 1
	MEMORY_SSH_IDENTITY="$key"
	memory_ssh_public_key "$key" || {
		err 'Could not obtain a valid public key; no private key is displayed.'
		return 1
	}
	rc=0
	memory_ssh_check || rc=$?
	((rc == 0)) && return 0
	((rc == 1)) || return 1
	msg '  Keep the private key on this machine. Future terminals may need ssh-add again.'
	msg '  In a future terminal without an agent, run:'
	# shellcheck disable=SC2016  # Instructions for the user's future shell.
	msg '    eval "$(ssh-agent -s)"'
	printf '    ssh-add %q\n' "$key"
	for attempt in 1 2 3; do
		ask "  After adding the public key to GitHub ($attempt/3): Enter to retry, or type skip: " retry
		[[ "$ANSWER" == retry ]] || return 1
		rc=0
		memory_ssh_check || rc=$?
		((rc == 0)) && return 0
		((rc == 1)) || return 1
		msg '  GitHub has not accepted the key yet. Check the account and Authentication Key type.'
	done
	return 1
}

# The memory vault is the one piece a new machine cannot guess: it is the
# user's private repository. Asked only when Agentbot is installed and no vault
# is configured yet, as free text that Enter skips, so a run without memory
# stays one question long. A failure is recorded and never fails the run.
setup_memory_vault() {
	local launcher="$AGENTBOT_DIR/bin/agentbot" source rc=0 MEMORY_SSH_IDENTITY=''
	[[ -x "$launcher" ]] || return 0
	"$launcher" memory status >/dev/null 2>&1 || rc=$?
	((rc == 2)) || return 0 # configured already, or not ours to fix here
	step 'Memory vault'
	msg '  An empty Git repository will be initialized as a new vault; nothing is pushed.'
	ask '  Your memory vault: its Git URL, or a folder already on this machine (Enter to skip): ' ''
	source="$ANSWER"
	if [[ -z "$source" ]]; then
		record 'SKIPPED   memory vault (later: agentbot menu, then Memory)'
		return 0
	fi
	rc=0
	case "$source" in
	*://* | git@*:*)
		ask "  Clone it into [$HOME/agent-memory]: " "$HOME/agent-memory"
		local destination="$ANSWER"
		case "$source" in
		git@github.com:* | ssh://git@github.com/* | ssh://git@github.com:22/*)
			if ! prepare_memory_github_ssh; then
				record 'SKIPPED   memory vault (GitHub SSH access is not ready)'
				return 0
			fi
			;;
		esac
		if [[ -n "${MEMORY_SSH_IDENTITY:-}" ]]; then
			"$launcher" memory setup --clone "$source" --dest "$destination" \
				--ssh-key "$MEMORY_SSH_IDENTITY" --yes || rc=$?
		else
			"$launcher" memory setup --clone "$source" --dest "$destination" --yes || rc=$?
		fi
		;;
	*) "$launcher" memory setup --path "$source" --yes || rc=$? ;;
	esac
	if ((rc == 0)); then
		record_phase 'memory vault'
	else
		record 'FAILED   memory vault (retry: agentbot menu, then Memory)'
	fi
	return 0
}

# --- plan and summary --------------------------------------------------------

destination_note() {
	if [[ -e "$1" ]]; then
		printf 'reuse if it matches, otherwise stop'
	else
		printf 'clone'
	fi
}

# The plan is shown, not gated. The selection above is the decision, and
# everything after it follows from it: a destination that cannot be used safely
# stops the run with a report rather than a question, so a second confirmation
# only stands between the operator and the setup they asked for.
print_plan() {
	step 'Plan'
	if ((WANT_DOTFILES == 1)); then
		msg "  Dotfiles  $DOTFILES_DIR   ($(destination_note "$DOTFILES_DIR"))"
	fi
	if ((WANT_AGENTBOT == 1)); then
		msg "  Agentbot  $AGENTBOT_DIR   ($(destination_note "$AGENTBOT_DIR"))"
	fi
	msg ''
	if ((WANT_DOTFILES == 1)); then
		msg '  Then: component menu, install, update.'
	fi
	if ((WANT_AGENTBOT == 1)); then
		msg '  Then: Agentbot install and update.'
	fi
	msg ''
	msg '  Proceeding.'
}

print_summary() {
	step 'Summary'
	if ((${#SUMMARY[@]} == 0)); then
		msg '  Nothing to do.'
	else
		printf '  %s\n' "${SUMMARY[@]}"
		msg ''
		local finished
		finished="$(now_epoch)"
		msg "  Started   $(clock_time "$RUN_STARTED_EPOCH")"
		msg "  Finished  $(clock_time "$finished")"
		msg "  Total     $(format_duration "$((finished - RUN_STARTED_EPOCH))")."
	fi
	msg ''
	if ((WANT_AGENTBOT == 1)); then
		msg '  Next: run "agentbot boot" inside a repository to render its agent policy.'
	else
		msg "  Next: rerun this script and choose Agentbot to add it, or clone it to $AGENTBOT_DIR."
	fi
}

# One Doctor, shown once, after the memory vault: the update's own run is a
# silent gate that rolls it back on errors. A finding here is reported, not a
# failed setup: the steps themselves succeeded.
agentbot_health_check() {
	step 'Health check'
	if "$AGENTBOT_DIR/bin/agentbot" doctor; then
		record_phase 'agentbot doctor'
	else
		record 'CHECK     agentbot doctor (see the table above)'
	fi
}

# The shell that ran this predates everything just installed: the stowed
# .bashrc, ~/.local/bin, nvm, and the docker group are all invisible to it.
# Offer a fresh login shell rather than leaving the operator to work out why
# half the new commands are missing.
start_new_shell() {
	((WANT_DOTFILES == 1)) || return 0
	# Dotfiles does not link its shell files on a Mac yet, so a new shell would
	# find nothing the old one does not.
	if is_macos; then
		msg "  Your shell files were not changed. Add $HOME/.local/bin to PATH in them to use the installed tools."
		return 0
	fi
	if ! interactive; then
		msg '  Run "exec bash -l" in a terminal to pick up the new environment.'
		return 0
	fi
	msg ''
	msg '  Reloading the shell so the new PATH, aliases, and groups apply.'
	msg '  Type "exit" to return to the shell you started from.'
	# stdin is the curl pipe under the documented one-liner, so the new shell
	# reads the terminal directly or it would see EOF and exit immediately.
	exec bash -l </dev/tty
}

main() {
	local failed=0
	if is_macos; then
		prepare_macos || return 1
	fi
	# Report whatever happened, including on failure: a run that dies with no
	# summary leaves the operator guessing which steps ran.
	trap print_summary EXIT
	msg ''
	msg "  Started at $(clock_time "$RUN_STARTED_EPOCH")."
	preflight
	choose_targets
	print_plan
	ensure_git

	# Shared code first: whichever of the two runs next loads from it, so a
	# failure here must stop before an installer dies on a missing checkout.
	obtain_repo "$SHARED_URL" "$SHARED_DIR" 'Shared library'
	prepare_github_token

	if ((WANT_DOTFILES == 1)); then
		obtain_repo "$DOTFILES_URL" "$DOTFILES_DIR" Dotfiles
	fi
	if ((WANT_AGENTBOT == 1)); then
		obtain_repo "$AGENTBOT_URL" "$AGENTBOT_DIR" Agentbot
	fi

	if ((WANT_DOTFILES == 1)); then
		run_dotfiles
	fi

	if ((WANT_AGENTBOT == 1)); then
		if ((WANT_DOTFILES == 1)); then
			msg ''
			msg '  Dotfiles setup is complete.'
		fi
		# Not `run_agentbot && ...`: a failure on the left of && neither stops
		# the script nor reaches its exit status, so a failed Agentbot phase
		# ended the run with status 0.
		if run_agentbot; then
			if ((AGENTBOT_DECLINED == 0)); then
				setup_memory_vault
				agentbot_health_check
			fi
		else
			failed=1
		fi
	fi

	# Print the summary here rather than leaving it to the trap: offer_new_shell
	# may exec, and exec does not run EXIT traps. The trap stays armed for every
	# path that fails before reaching this point.
	print_summary
	trap - EXIT
	if ((failed == 1)); then
		msg '  Fix the failed step above, then rerun this script.'
		return 1
	fi
	start_new_shell
}

if [[ "${BOOTSTRAP_SOURCE_ONLY:-0}" != 1 ]]; then
	main "$@"
fi
