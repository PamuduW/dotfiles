# shellcheck shell=bash
# Requires: DOTFILES_DIR

apply_git_config() {
	# Guarded, not assumed: these are collected by the installer menu, and a
	# caller that reached here without them killed the whole run on an unbound
	# variable rather than reporting one component it could not do.
	if [[ -z "${SETUP_GIT_NAME:-}" || -z "${SETUP_GIT_EMAIL:-}" ]]; then
		log_warn 'Git identity needs a name and email; set them with: dotfiles menu'
		return 1
	fi
	git config --global user.name "$SETUP_GIT_NAME" || return $?
	git config --global user.email "$SETUP_GIT_EMAIL" || return $?
	log_ok "Git configured: $SETUP_GIT_NAME <$SETUP_GIT_EMAIL>"
}

configure_wsl() {
	local conf="${DOTFILES_WSL_CONF:-/etc/wsl.conf}" rendered backup_file

	if [[ -f "$conf" ]] &&
		wsl_conf_has_setting "$conf" boot systemd true &&
		wsl_conf_has_setting "$conf" interop appendWindowsPath true; then
		log_skip "$conf already configured"
		return 0
	fi

	log_step "Configure $conf"
	rendered="$(mktemp)" || return 1
	if ! wsl_conf_render_required "$conf" >"$rendered"; then
		rm -f "$rendered"
		log_warn "Could not render a safe WSL configuration"
		return 1
	fi

	if [[ "$conf" == /etc/* ]]; then
		if [[ -f "$conf" ]]; then
			backup_file="${conf}.bak.$(date +%Y%m%d_%H%M%S)"
			sudo cp "$conf" "$backup_file" || {
				rm -f "$rendered"
				return 1
			}
			log_ok "Backed up existing WSL config to $backup_file"
		fi
		sudo install -m 0644 "$rendered" "$conf" || {
			rm -f "$rendered"
			return 1
		}
	else
		[[ -f "$conf" ]] && cp "$conf" "${conf}.bak"
		install -m 0644 "$rendered" "$conf" || {
			rm -f "$rendered"
			return 1
		}
	fi
	rm -f "$rendered"

	log_ok "WSL config updated (restart WSL to apply: wsl --shutdown)"
}

find_windows_git_credential_manager() {
	local path
	[[ "$OSTYPE" != darwin* ]] || return 1
	local -a candidates=(
		"/mnt/c/Program Files/Git/mingw64/bin/git-credential-manager.exe"
		"/mnt/c/Program Files (x86)/Git/mingw64/bin/git-credential-manager.exe"
		"/mnt/c/Program Files/Git/mingw64/libexec/git-core/git-credential-manager.exe"
	)

	for path in "${candidates[@]}"; do
		if [[ -f "$path" ]]; then
			printf '%s\n' "$path"
			return 0
		fi
	done
	return 1
}

configure_git_submodule_defaults() {
	# These cover checkout/fetch/push/status. They deliberately do not cover
	# `git clone`: git-config(1) lists clone as unsupported by submodule.recurse
	# and there is no clone.recurseSubmodules key. Recursive clone is handled by
	# the stowed `git` executable wrapper instead.
	git config --global submodule.recurse true || return $?
	git config --global fetch.recurseSubmodules on-demand || return $?
	git config --global push.recurseSubmodules check || return $?
	git config --global status.submoduleSummary true || return $?
	log_ok "Git submodule defaults: recurse, on-demand fetch, checked push, status summary"
}

configure_git_global_ignores() {
	# Lines are added, never rewritten: the file also holds the operator's own
	# patterns, so it is not stowed. Boost's Bash hook records every agent
	# command under .boost/hook-meta/ in whatever directory the shell is in.
	# VibeWise keeps notes about the learner in a project's .vibe-wise/, which
	# must never be committed by accident; nor must Playwright CLI's snapshots.
	local file pattern added=0
	local -a patterns=('**/.boost/hook-meta/' '**/.vibe-wise/' '**/.playwright-cli/')
	file="$(git config --global --type=path --get core.excludesFile || true)"
	[[ -n "$file" ]] || file="${XDG_CONFIG_HOME:-$HOME/.config}/git/ignore"
	mkdir -p "$(dirname "$file")" || return 1
	touch "$file" || return 1
	for pattern in "${patterns[@]}"; do
		grep -Fxq -- "$pattern" "$file" && continue
		[[ ! -s "$file" || -z "$(tail -c1 "$file")" ]] || printf '\n' >>"$file"
		printf '%s\n' "$pattern" >>"$file" || return 1
		added=$((added + 1))
	done
	if ((added > 0)); then
		log_ok "Git global ignores: added $added pattern(s) to $file"
	else
		log_skip "Git global ignores already present in $file"
	fi
}

configure_git_settings() {
	local gcm_path=''
	# Moved here from the install preamble, which set it on every run whatever
	# was selected -- an operator who turned every Git component off still had
	# their global config written to, silently. This component is the one that
	# says it configures Git.
	git config --global init.defaultBranch main || return 1
	configure_git_submodule_defaults || return 1
	configure_git_global_ignores || return 1
	if gcm_path="$(find_windows_git_credential_manager)"; then
		# Git hands this value to a shell, so the space in "Program Files" is
		# escaped. Only an earlier Windows GCM entry is replaced: a helper of the
		# operator's own stays, and is asked first.
		git config --global --replace-all credential.helper "$(printf '%q' "$gcm_path")" \
			'git-credential-manager(-core)?(\.exe)?$' || return 1
		log_ok "Git credential helper: $gcm_path"
	else
		log_skip "No Windows Git Credential Manager; any credential helper you already use is kept"
	fi
}

post_install_fixes() {
	mkdir -p "$HOME/bin"
	if command -v fdfind >/dev/null 2>&1 && [[ ! -e "$HOME/bin/fd" ]]; then
		ln -s "$(command -v fdfind)" "$HOME/bin/fd"
	fi
}

DOTFILES_BACKUP_DIR=''

_dotfiles_managed_targets() {
	printf '%s\n' bash/.bashrc bash/.bash_aliases readline/.inputrc \
		bin/bin/ex bin/bin/clip bin/bin/ai-brief bin/bin/cloud-lab bin/bin/codex-rc bin/bin/git bin/bin/dotfiles
	# It drives Windows, so only WSL gets it.
	[[ "${COMP_PLATFORM:-}" != wsl ]] || printf 'bin/bin/keep-awake\n'
}

# stow_packages [stow option...]
stow_packages() {
	local -a skip=()
	[[ "${COMP_PLATFORM:-}" == wsl ]] || skip=(--ignore='keep-awake')
	stow "$@" "${skip[@]}" --dir "$DOTFILES_DIR" --target "$HOME" bash bin readline
}

backup_existing_dotfiles() {
	local source relative target
	DOTFILES_BACKUP_DIR=''
	while read -r source; do
		relative="${source#*/}"
		target="$HOME/$relative"
		[[ "$relative" != bin/* || ! -L "$HOME/bin" ]] || continue
		[[ -e "$target" && ! -L "$target" ]] || continue
		if [[ -z "$DOTFILES_BACKUP_DIR" ]]; then
			DOTFILES_BACKUP_DIR="$(mktemp -d "$DOTFILES_DIR/old_bash_$(date +%Y%m%d_%H%M%S).XXXXXX")" || return 1
			log_step "Back up existing dotfiles to: $DOTFILES_BACKUP_DIR"
		fi
		mkdir -p -- "$(dirname -- "$DOTFILES_BACKUP_DIR/$relative")" || return 1
		mv -T -- "$target" "$DOTFILES_BACKUP_DIR/$relative" || return 1
		log_ok "Backed up $relative"
	done < <(_dotfiles_managed_targets)
}

restore_dotfiles_backup() {
	local source relative target backup failed=0
	[[ -n "$DOTFILES_BACKUP_DIR" ]] || return 0
	while read -r source; do
		relative="${source#*/}"
		target="$HOME/$relative"
		backup="$DOTFILES_BACKUP_DIR/$relative"
		[[ -e "$backup" ]] || continue
		if [[ "$relative" == bin/* && -L "$HOME/bin" ]] ||
			! mv -nT -- "$backup" "$target" || [[ -e "$backup" ]]; then
			printf '  Error restoring %s. Backup remains at %s.\n' "$target" "$backup" >&2
			failed=1
		fi
	done < <(_dotfiles_managed_targets)
	# Remove only the known staging directories, never an empty original directory.
	rmdir -- "$DOTFILES_BACKUP_DIR/bin" "$DOTFILES_BACKUP_DIR" 2>/dev/null || :
	((failed == 0))
}

remove_obsolete_claude_rc_link() {
	local link="$HOME/bin/claude-rc"
	local expected resolved
	expected="$(readlink -f -- "${DOTFILES_DIR:?}/bin/bin/claude-rc" 2>/dev/null || true)"
	[[ -n "$expected" ]] || return 0
	[[ -L "$link" ]] || return 0
	resolved="$(readlink -f -- "$link" 2>/dev/null || true)"
	[[ -n "$resolved" && "$resolved" == "$expected" ]] || return 0
	rm -f -- "$link"
}

stow_dotfiles() (
	local DOTFILES_BACKUP_DIR='' source target bin_created=0 obsolete=''
	local -a vacant=()
	if ! command -v stow >/dev/null 2>&1; then
		echo "Error: 'stow' is not installed." >&2
		return 1
	fi
	if [[ -L "$HOME/bin" && "$(readlink -f -- "$HOME/bin")" != "$DOTFILES_DIR/bin/bin" ]]; then
		echo "Error: ~/bin is redirected outside the Stow package." >&2
		return 1
	fi

	# shellcheck disable=SC2329  # Invoked by the subshell EXIT trap.
	_stow_rollback() {
		local rc="$1"
		trap - EXIT
		for source in "${vacant[@]}"; do
			target="$HOME/${source#*/}"
			[[ "$source" != bin/* || ! -L "$HOME/bin" ]] || continue
			if [[ -L "$target" && "$(readlink -f -- "$target")" == "$DOTFILES_DIR/$source" ]]; then
				rm -f -- "$target" || rc=1
			fi
		done
		if [[ -n "$obsolete" && ! -L "$HOME/bin" && ! -L "$HOME/bin/claude-rc" ]]; then
			ln -s -- "$obsolete" "$HOME/bin/claude-rc" || rc=1
		fi
		restore_dotfiles_backup || rc=1
		if ((bin_created)); then rmdir -- "$HOME/bin" 2>/dev/null || :; fi
		exit "$rc"
	}
	trap '_stow_rollback "$?"' EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM

	backup_existing_dotfiles || return $?
	if [[ ! -e "$HOME/bin" ]]; then
		mkdir -- "$HOME/bin" || return 1
		bin_created=1
	fi
	while read -r source; do
		target="$HOME/${source#*/}"
		[[ -e "$target" || -L "$target" ]] || vacant+=("$source")
	done < <(_dotfiles_managed_targets)
	log_step "Apply stow packages: bash, bin, readline"
	stow_packages --no-folding || return $?
	if [[ -L "$HOME/bin/claude-rc" ]]; then
		obsolete="$(readlink -- "$HOME/bin/claude-rc")" || return 1
	fi
	remove_obsolete_claude_rc_link || return $?
	ensure_bash_profile_sources_bashrc || return $?
	trap - EXIT INT TERM
	log_ok "Dotfiles stowed successfully"
)

ensure_bash_profile_sources_bashrc() {
	local bash_profile="$HOME/.bash_profile" hidden

	# A new ~/.bash_profile would stop bash reading ~/.profile, and with it
	# the PATH entries ~/.profile adds for non-interactive login shells.
	if [[ ! -e "$bash_profile" && ! -e "$HOME/.bash_login" ]] &&
		grep -Fq '.bashrc' "$HOME/.profile" 2>/dev/null; then
		log_skip "$HOME/.profile already sources $HOME/.bashrc"
		return 0
	fi

	# Bash reads only the first of these, so a new file has to load the one it
	# would otherwise hide.
	if [[ ! -e "$bash_profile" ]]; then
		for hidden in .bash_login .profile; do
			[[ -e "$HOME/$hidden" ]] || continue
			# shellcheck disable=SC2016  # Write a portable literal for the target shell.
			printf '. "$HOME/%s"\n' "$hidden" >"$bash_profile" || return 1
			break
		done
	fi
	touch "$bash_profile" || return 1

	# shellcheck disable=SC2016  # Search for and write literal shell source lines.
	if grep -Fq '. "$HOME/.bashrc"' "$bash_profile" ||
		grep -Fq '. ~/.bashrc' "$bash_profile" ||
		grep -Fq 'source "$HOME/.bashrc"' "$bash_profile" ||
		grep -Fq 'source ~/.bashrc' "$bash_profile"; then
		log_skip "$HOME/.bash_profile already sources $HOME/.bashrc"
		return 0
	fi

	{
		echo ""
		echo "# Load interactive bash settings for login shells"
		# shellcheck disable=SC2016  # Write a portable literal for the target shell.
		echo 'if [ -f "$HOME/.bashrc" ]; then'
		# shellcheck disable=SC2016  # Write a portable literal for the target shell.
		echo '	. "$HOME/.bashrc"'
		echo 'fi'
	} >>"$bash_profile" || return 1

	log_ok "Updated ~/.bash_profile to source ~/.bashrc"
}
