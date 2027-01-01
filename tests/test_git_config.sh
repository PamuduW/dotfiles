#!/usr/bin/env bash
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$TEST_DIR/.." && pwd)"
# shellcheck source=tests/lib/harness.sh
source "$TEST_DIR/lib/harness.sh"
test_harness_init
PATH="$ORIGINAL_PATH"
export PATH

test_harness_report_init

DOTFILES_DIR="$ROOT"
export DOTFILES_DIR
source "$ROOT/scripts/lib/installers/logging.sh"
source "$ROOT/scripts/lib/installers/stow.sh"
source "$ROOT/scripts/lib/components/probes.sh"

reset_git_config() {
	rm -f -- "$HOME/.gitconfig" "$XDG_CONFIG_HOME/git/ignore"
}

test_submodule_defaults_are_configured_without_gcm() (
	reset_git_config
	find_windows_git_credential_manager() { return 1; }

	local output
	output="$(configure_git_settings)" || return 1
	[[ "$output" != *'[WARN]'* ]] || return 1

	[[ "$(git config --global --get submodule.recurse)" == true ]] || return 1
	[[ "$(git config --global --get fetch.recurseSubmodules)" == on-demand ]] || return 1
	[[ "$(git config --global --get push.recurseSubmodules)" == check ]] || return 1
	[[ "$(git config --global --get status.submoduleSummary)" == true ]] || return 1
	[[ -z "$(git config --global --get-all credential.helper || true)" ]]
)

test_existing_helper_is_preserved_when_gcm_is_missing() (
	reset_git_config
	git config --global credential.helper libsecret
	find_windows_git_credential_manager() { return 1; }

	configure_git_settings >/dev/null || return 1

	[[ "$(git config --global --get credential.helper)" == libsecret ]]
)

test_detected_gcm_and_submodule_defaults_are_all_configured() (
	reset_git_config
	find_windows_git_credential_manager() {
		printf '%s\n' '/mnt/c/Program Files/Git/mingw64/bin/git-credential-manager.exe'
	}

	configure_git_settings >/dev/null || return 1

	[[ "$(git config --global --get credential.helper)" == '/mnt/c/Program\ Files/Git/mingw64/bin/git-credential-manager.exe' ]] || return 1
	[[ "$(git config --global --get submodule.recurse)" == true ]] || return 1
	[[ "$(git config --global --get fetch.recurseSubmodules)" == on-demand ]] || return 1
	[[ "$(git config --global --get push.recurseSubmodules)" == check ]] || return 1
	[[ "$(git config --global --get status.submoduleSummary)" == true ]]
)

# A helper that records what Git asked it and answers with a made-up account.
make_credential_helper() {
	local path="$1" answer="$2"
	mkdir -p "$(dirname "$path")"
	# shellcheck disable=SC2016  # Expanded by the helper itself.
	printf '#!/bin/sh\necho "$1" >>"$0.log"\ncat >/dev/null\n[ "$1" != get ] || printf "%%b" "%s"\n' "$answer" >"$path"
	chmod +x "$path"
}

# What Git itself answers, never from a terminal, an editor or another helper.
ask_git() {
	printf 'protocol=https\nhost=example.invalid\n\n' |
		env -u SSH_ASKPASS GIT_CONFIG_NOSYSTEM=1 GIT_ASKPASS='' GIT_TERMINAL_PROMPT=0 \
			"${DOTFILES_REAL_GIT:-git}" credential fill 2>&1
}

test_git_can_run_the_helper_it_was_given() (
	reset_git_config
	local gcm="$TEST_HARNESS_ROOT/Program Files (x86)/git-credential-manager.exe"
	make_credential_helper "$gcm" 'username=windows\npassword=made-up\n'
	find_windows_git_credential_manager() { printf '%s\n' "$gcm"; }

	# What earlier versions saved, which Git cannot run.
	git config --global credential.helper "$gcm"
	! ask_git >/dev/null || return 1

	configure_git_settings >/dev/null || return 1
	configure_git_settings >/dev/null || return 1
	[[ "$(git config --global --get-all credential.helper | wc -l)" -eq 1 ]] || return 1
	[[ "$(ask_git)" == *username=windows* ]]
)

test_personal_helpers_are_kept_and_asked_first() (
	reset_git_config
	local own="$TEST_HARNESS_ROOT/own-helper" gcm="$TEST_HARNESS_ROOT/gcm/git-credential-manager.exe"
	make_credential_helper "$own" 'username=own\npassword=made-up\n'
	make_credential_helper "$gcm" 'username=windows\npassword=made-up\n'
	find_windows_git_credential_manager() { printf '%s\n' "$gcm"; }
	git config --global --add credential.helper ''
	git config --global --add credential.helper "$own"

	configure_git_settings >/dev/null || return 1
	[[ "$(git config --global --get-all credential.helper)" == $'\n'"$own"$'\n'"$gcm" ]] || return 1
	[[ "$(ask_git)" == *username=own* ]] || return 1
	[[ ! -e "$gcm.log" ]] || return 1

	# It has nothing for this address, so the next one is asked.
	make_credential_helper "$own" ''
	[[ "$(ask_git)" == *username=windows* ]]
)

test_a_cancelled_access_prompt_ends_the_command() (
	reset_git_config
	local first="$TEST_HARNESS_ROOT/cancelled" second="$TEST_HARNESS_ROOT/next" output
	make_credential_helper "$second" 'username=next\npassword=made-up\n'
	find_windows_git_credential_manager() { return 1; }
	configure_git_settings >/dev/null || return 1
	git config --global --add credential.helper "$first"

	# Cancelled without an answer: Git does not wait at a terminal instead.
	make_credential_helper "$first" ''
	! output="$(ask_git)" || return 1
	[[ "$output" == *'terminal prompts disabled'* ]] || return 1

	# A helper that says to stop is the last one asked.
	make_credential_helper "$first" 'quit=1\n'
	git config --global --add credential.helper "$second"
	! output="$(ask_git)" || return 1
	[[ "$output" == *'told us to quit'* && ! -e "$second.log" ]]
)

test_probe_distinguishes_complete_partial_and_incomplete_configuration() (
	reset_git_config
	git config --global credential.helper libsecret
	git config --global submodule.recurse true
	git config --global fetch.recurseSubmodules on-demand
	git config --global push.recurseSubmodules check
	git config --global status.submoduleSummary true
	[[ "$(_comp_probe_git_credential)" == 'configured|credential helper + recursive submodule defaults' ]] || return 1

	git config --global --unset-all credential.helper
	[[ "$(_comp_probe_git_credential)" == 'configured|recursive submodule defaults; HTTPS credential helper optional' ]] || return 1

	git config --global --unset-all status.submoduleSummary
	[[ "$(_comp_probe_git_credential)" == 'check|Git configuration incomplete' ]]
)

test_global_ignores_are_added_once_and_keep_existing_lines() (
	reset_git_config
	local ignore="$XDG_CONFIG_HOME/git/ignore"
	mkdir -p "$(dirname "$ignore")"
	printf '%s' '**/.claude/settings.local.json' >"$ignore"
	find_windows_git_credential_manager() { return 1; }

	configure_git_settings >/dev/null || return 1
	configure_git_settings >/dev/null || return 1

	[[ "$(cat "$ignore")" == $'**/.claude/settings.local.json\n**/.boost/hook-meta/\n**/.vibe-wise/\n**/.playwright-cli/' ]]
)

test_ssh_protocol_does_not_require_an_https_helper() (
	reset_git_config
	find_windows_git_credential_manager() { return 1; }
	configure_git_settings >/dev/null || return 1
	local fake_bin="$TEST_HARNESS_ROOT/ssh-gh-bin" protocol result
	mkdir -p "$fake_bin"
	cat >"$fake_bin/gh" <<'SH'
#!/usr/bin/env bash
[[ "$*" == 'config get git_protocol --host github.com' ]] || exit 1
printf '%s\n' "$TEST_GH_PROTOCOL"
SH
	chmod +x "$fake_bin/gh"
	export PATH="$fake_bin:$PATH"
	for protocol in ssh https ''; do
		export TEST_GH_PROTOCOL="$protocol"
		if [[ "$protocol" == ssh ]]; then
			result='configured|GitHub SSH protocol + recursive submodule defaults'
		else
			result='configured|recursive submodule defaults; HTTPS credential helper optional'
		fi
		[[ "$(_comp_probe_git_credential)" == "$result" ]] || return 1
		[[ "$(python3 -c "import sys; sys.path.insert(0, sys.argv[1]); import probes; print(probes.git_credential())" "$DOTFILES_SHARED_LIB/python")" == "$result" ]] || return 1
	done
	export TEST_GH_PROTOCOL=ssh
	git config --global --unset-all status.submoduleSummary
	[[ "$(_comp_probe_git_credential)" == 'check|Git configuration incomplete' ]] || return 1
	[[ "$(python3 -c "import sys; sys.path.insert(0, sys.argv[1]); import probes; print(probes.git_credential())" "$DOTFILES_SHARED_LIB/python")" == 'check|Git configuration incomplete' ]]
)

test_global_ignores_follow_core_excludes_file() (
	reset_git_config
	# shellcheck disable=SC2088  # Git expands the tilde itself; that is under test.
	git config --global core.excludesFile '~/custom-ignore'
	find_windows_git_credential_manager() { return 1; }

	configure_git_settings >/dev/null || return 1

	grep -Fxq '**/.boost/hook-meta/' "$HOME/custom-ignore" || return 1
	grep -Fxq '**/.vibe-wise/' "$HOME/custom-ignore" || return 1
	[[ ! -e "$XDG_CONFIG_HOME/git/ignore" ]]
)

expect_success 'submodule defaults do not depend on Windows GCM' test_submodule_defaults_are_configured_without_gcm
expect_success 'missing GCM preserves an existing credential helper' test_existing_helper_is_preserved_when_gcm_is_missing
expect_success 'detected GCM is configured with all submodule defaults' test_detected_gcm_and_submodule_defaults_are_all_configured
expect_success 'Git can run the Windows helper from a folder with a space' test_git_can_run_the_helper_it_was_given
expect_success 'personal credential helpers are kept and asked first' test_personal_helpers_are_kept_and_asked_first
expect_success 'a cancelled credential prompt ends the command' test_a_cancelled_access_prompt_ends_the_command
expect_success 'Git configuration probe distinguishes full and partial states' test_probe_distinguishes_complete_partial_and_incomplete_configuration
expect_success 'global ignores are added once and keep existing lines' test_global_ignores_are_added_once_and_keep_existing_lines
expect_success 'global ignores follow core.excludesFile' test_global_ignores_follow_core_excludes_file
expect_success 'SSH protocol needs no HTTPS helper in Bash and Python probes' test_ssh_protocol_does_not_require_an_https_helper

finish_tests
