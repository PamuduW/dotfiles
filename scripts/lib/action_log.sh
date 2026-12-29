# shellcheck shell=bash
# Action logging for mutating workflows. Sourced by scripts/install.sh (menu
# paths) and bin/bin/dotfiles (direct commands) so both log the same way.

if [[ "${_DOTFILES_ACTION_LOG_LOADED:-0}" == 1 ]]; then
	return 0
fi
_DOTFILES_ACTION_LOG_LOADED=1

# Keep the newest N logs so an unattended machine cannot grow the directory
# without bound.
DOTFILES_LOG_RETAIN="${DOTFILES_LOG_RETAIN:-20}"

LOG_DIR="${DOTFILES_DIR}/log"
LOG_FILE=''
RAW_LOG_FILE=''
DOTFILES_LOG_ACTIVE=false
_ACTION_LOG_LOCK_PID=''
_ACTION_LOG_SAVED_OUT=''
_ACTION_LOG_SAVED_ERR=''
_ACTION_LOG_TEE_PID=''
_ACTION_LOG_OWNER=$BASHPID

# Turn a raw tee'd terminal capture into a readable log: carriage returns become
# newlines, CSI and OSC escape sequences are dropped, trailing blanks trimmed.
# Bash writes the control characters, because only GNU sed knows \r and \x1b.
_clean_log_stream() {
	LC_ALL=C sed \
		-e $'s,\r,\\\n,g' \
		-e $'s,\x1b\\[[0-9;?]*[ -/]*[@-~],,g' \
		-e $'s,\x1b\\][^\x07\x1b]*\x07,,g' \
		-e $'s,\x1b\\][^\x07\x1b]*\x1b\\\\,,g' \
		-e 's,[[:space:]]*$,,'
}

# A child cannot set FD_CLOEXEC on the logger's fds, and those fds are
# inherited by tee/sleep/apt. Hold the exclusive lock in a dedicated process
# that dies with the logger and never execs a child. setpriv --pdeathsig does
# that at once; macOS has no counterpart, so there the holder checks every second
# whether the logger is still its parent.
_action_log_start_lock() {
	local status='' owner="$BASHPID"
	local -a die_with_logger=()
	! command -v setpriv >/dev/null 2>&1 || die_with_logger=(setpriv --pdeathsig KILL)
	command -v perl >/dev/null 2>&1 || return 1
	# The perl program is passed as a literal; $ARGV is perl, not bash.
	# shellcheck disable=SC2016
	exec {_ACTION_LOG_LOCK_RD}< <(
		exec "${die_with_logger[@]}" perl -e '
			use Fcntl qw(LOCK_EX O_RDWR);
			sysopen(my $fh, $ARGV[0], O_RDWR) or exit 1;
			flock($fh, LOCK_EX) or exit 1;
			select STDOUT;
			$| = 1;
			print "locked\n";
			sleep 1 while getppid() == $ARGV[1];
		' -- "$RAW_LOG_FILE" "$owner"
	)
	_ACTION_LOG_LOCK_PID=$!
	IFS= read -r -t 5 status <&"${_ACTION_LOG_LOCK_RD}" || status=''
	exec {_ACTION_LOG_LOCK_RD}>&-
	if [[ "$status" != locked ]]; then
		_action_log_release_lock
		return 1
	fi
}

_action_log_release_lock() {
	if [[ -n "${_ACTION_LOG_LOCK_PID:-}" ]]; then
		kill "$_ACTION_LOG_LOCK_PID" 2>/dev/null || true
		wait "$_ACTION_LOG_LOCK_PID" 2>/dev/null || true
		_ACTION_LOG_LOCK_PID=''
	fi
}

# A raw capture exists before its lock holder can take the lock: the file is
# created here, and the flock is acquired a process spawn later. Inside that
# window the file is indistinguishable from one abandoned by a dead run, and a
# concurrent prune deleted it -- which made the starting run's lock holder fail
# to open its own capture and report "could not lock action log", or, a moment
# later, leave that run writing its whole log to an unlinked inode.
#
# The window is milliseconds; the grace is seconds. An abandoned capture younger
# than the grace simply waits for the next prune.
_ACTION_LOG_RAW_GRACE_SECONDS="${DOTFILES_ACTION_LOG_RAW_GRACE_SECONDS:-60}"

_action_log_raw_is_recent() {
	local file="$1" now mtime
	printf -v now '%(%s)T' -1 || return 1
	mtime="$(stat -c %Y -- "$file" 2>/dev/null)" || return 1
	((now - mtime < _ACTION_LOG_RAW_GRACE_SECONDS))
}

_action_log_raw_is_idle() {
	local file="$1" fd
	exec {fd}<>"$file" || return 0
	if flock -n "$fd"; then
		exec {fd}>&-
		return 0
	fi
	exec {fd}>&-
	return 1
}

_allocate_action_log_paths() {
	local stem
	for _ in 1 2 3 4 5 6 7 8; do
		stem="$(date '+%Y-%m-%d_%H-%M-%S_%N')_$BASHPID"
		LOG_FILE="$LOG_DIR/${stem}.log"
		RAW_LOG_FILE="${LOG_FILE}.raw"
		if (
			set -o noclobber
			: >"$RAW_LOG_FILE"
		) 2>/dev/null; then
			return 0
		fi
	done
	printf 'Error: could not allocate an exclusive action log.\n' >&2
	return 1
}

# tee sees EOF only once every writer has closed the log pipe, and a child that
# outlived the run still holds one: a probe left blocked on the docker socket
# the operator is not yet in the group for, or a daemon a package just started.
# An unbounded wait here hung the whole run after its last line was printed --
# every phase done, nothing left to say, and no prompt back.
#
# tee -a has written the capture as it went, so there is nothing left to flush;
# the wait exists to reap tee politely, and past this bound that is not worth
# the run. A run with no such child leaves on the first pass.
_ACTION_LOG_TEE_CLOSE_SECONDS="${DOTFILES_ACTION_LOG_TEE_CLOSE_SECONDS:-5}"

_action_log_close_tee() {
	local pid="$1" waited=0 limit
	limit=$((_ACTION_LOG_TEE_CLOSE_SECONDS * 10))
	while kill -0 "$pid" 2>/dev/null; do
		if ((waited >= limit)); then
			kill "$pid" 2>/dev/null || true
			break
		fi
		sleep 0.1
		waited=$((waited + 1))
	done
	wait "$pid" 2>/dev/null || true
}

finalize_log_file() {
	local tmp
	[[ "$DOTFILES_LOG_ACTIVE" == true ]] || return 0
	DOTFILES_LOG_ACTIVE=false
	if [[ -n "${_ACTION_LOG_SAVED_OUT:-}" ]]; then
		exec >&"${_ACTION_LOG_SAVED_OUT}"
		exec 2>&"${_ACTION_LOG_SAVED_ERR}"
		exec {_ACTION_LOG_SAVED_OUT}>&-
		exec {_ACTION_LOG_SAVED_ERR}>&-
		_ACTION_LOG_SAVED_OUT=''
		_ACTION_LOG_SAVED_ERR=''
	fi
	if [[ -n "${_ACTION_LOG_TEE_PID:-}" ]]; then
		_action_log_close_tee "$_ACTION_LOG_TEE_PID"
		_ACTION_LOG_TEE_PID=''
	fi
	if [[ -n "$RAW_LOG_FILE" && -f "$RAW_LOG_FILE" ]]; then
		tmp="${LOG_FILE}.tmp.$BASHPID"
		if _clean_log_stream <"$RAW_LOG_FILE" >"$tmp" && mv -f -- "$tmp" "$LOG_FILE"; then
			rm -f -- "$RAW_LOG_FILE"
		else
			rm -f -- "$tmp"
			_action_log_release_lock
			return 1
		fi
	fi
	_action_log_release_lock
}

# Drop idle .raw captures from runs that never finalized, then trim the
# finished logs down to the retention limit. Live captures stay locked.
_prune_action_logs() {
	local -a existing=()
	local file keep="$DOTFILES_LOG_RETAIN"
	[[ -d "$LOG_DIR" ]] || return 0
	[[ "$keep" =~ ^[0-9]+$ ]] || return 0

	for file in "$LOG_DIR"/*.log.raw; do
		[[ -f "$file" ]] || continue
		[[ "$file" == "$RAW_LOG_FILE" ]] && continue
		_action_log_raw_is_recent "$file" && continue
		_action_log_raw_is_idle "$file" || continue
		rm -f -- "$file"
	done

	mapfile -t existing < <(find "$LOG_DIR" -maxdepth 1 -type f -name '*.log' -print | sort -r)
	((${#existing[@]} > keep)) || return 0
	for file in "${existing[@]:$keep}"; do
		rm -f -- "$file"
	done
}

start_action_log() {
	[[ "$DOTFILES_LOG_ACTIVE" == true ]] && return 0
	_ACTION_LOG_OWNER=$BASHPID
	trap '_action_log_exit "$?"' EXIT
	mkdir -p "$LOG_DIR"
	_allocate_action_log_paths || return 1
	if ! _action_log_start_lock; then
		rm -f -- "$RAW_LOG_FILE"
		RAW_LOG_FILE=''
		LOG_FILE=''
		printf 'Error: could not lock action log.\n' >&2
		return 1
	fi
	DOTFILES_LOG_ACTIVE=true
	_prune_action_logs
	exec {_ACTION_LOG_SAVED_OUT}>&1
	exec {_ACTION_LOG_SAVED_ERR}>&2
	exec > >(tee -a "$RAW_LOG_FILE") 2>&1
	_ACTION_LOG_TEE_PID=$!
}

# This module is loaded by both owning entrypoints, including commands that
# never start a log. Keep cleanup installed across repeated menu actions.
_action_log_exit() {
	local status=$1
	if declare -F sudo_prime_cleanup >/dev/null 2>&1; then
		sudo_prime_cleanup || true
	fi
	if [[ "$_ACTION_LOG_OWNER" == "$BASHPID" ]]; then
		finalize_log_file || true
	fi
	if [[ -n "$_ACTION_LOG_PREVIOUS_EXIT" ]]; then
		# Restore the incoming status for the existing handler's first command.
		if (exit "$status"); then
			eval "$_ACTION_LOG_PREVIOUS_EXIT"
		else
			eval "$_ACTION_LOG_PREVIOUS_EXIT"
		fi
	fi
	return "$status"
}

_ACTION_LOG_PREVIOUS_EXIT=$(trap -p EXIT)
if [[ -n "$_ACTION_LOG_PREVIOUS_EXIT" ]]; then
	# trap -p emits shell-quoted arguments; decode the handler without changing it.
	_action_log_decode_exit() {
		eval "set -- ${1#trap -- }"
		_ACTION_LOG_PREVIOUS_EXIT=$1
	}
	_action_log_decode_exit "$_ACTION_LOG_PREVIOUS_EXIT"
	unset -f _action_log_decode_exit
fi
trap '_action_log_exit "$?"' EXIT
# Preserve any existing signal policy. Otherwise exit through the common cleanup.
for _action_log_signal in HUP INT TERM; do
	if [[ -z "$(trap -p "$_action_log_signal")" ]]; then
		case "$_action_log_signal" in
		HUP) trap 'exit 129' HUP ;;
		INT) trap 'exit 130' INT ;;
		TERM) trap 'exit 143' TERM ;;
		esac
	fi
done
unset _action_log_signal
