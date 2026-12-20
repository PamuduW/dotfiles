# shellcheck shell=bash

_nvm_moving_default() {
	local file="${NVM_DIR:-$HOME/.nvm}/alias/default"
	[[ -f "$file" && "$(<"$file")" == 'lts/*' ]]
}

_nvm_pin_node() {
	local version="$1"
	if [[ ! "$version" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
		[[ "$(node --version)" != "$version" ]] ||
		! npm --version >/dev/null || ! npx --version >/dev/null; then
		log_warn 'Node.js, npm or npx failed verification. Keeping the previous default.'
		return 1
	fi
	_run_quiet_command 'nvm alias default' nvm alias --no-colors default "$version" || return $?
	[[ "$(nvm version default)" == "$version" ]]
}

_nvm_install_lts() {
	local previous version rc=0
	previous="$(nvm version default 2>/dev/null)" || previous=''
	# nvm rewrites its LTS aliases even when the download subsequently fails.
	if _nvm_moving_default; then
		if [[ -z "$previous" ]]; then
			previous="$(nvm version --only=lts node 2>/dev/null)" || {
				log_warn 'No installed LTS could be recovered. Run nvm install --lts and retry.'
				return 1
			}
		fi
		_run_quiet_command 'Activate installed LTS' nvm use --silent "$previous" || return $?
		_nvm_pin_node "$previous" || return $?
	fi

	_run_quiet_command 'nvm install --lts' nvm install --lts || rc=$?
	if ((rc == 0)); then
		version="$(nvm version 'lts/*')" && _nvm_pin_node "$version" || rc=$?
	fi
	if ((rc != 0)) && [[ "$previous" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
		_run_quiet_command 'Restore Node.js' nvm use --silent "$previous" || return $?
	fi
	return "$rc"
}
