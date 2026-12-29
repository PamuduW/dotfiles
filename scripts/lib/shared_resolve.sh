# shellcheck shell=bash
# Locate the dotfiles-shared checkout.
#
# This is the one piece of shared logic that cannot live in dotfiles-shared,
# because it is what finds it. It is therefore carried verbatim by both
# consumers on purpose, and is kept small and dependency-free for that reason:
# nothing here may source shared code, and it must work before any runtime is
# provisioned.
#
# Resolution order, first valid checkout wins:
#
#   1. $DOTFILES_SHARED_DIR          an operator naming the checkout outright
#   2. <parent of this repo>/dotfiles-shared
#                                    the sibling layout bootstrap.sh creates
#   3. $HOME/dotfiles-shared         the bootstrap default
#
# On success it publishes DOTFILES_SHARED_ROOT and DOTFILES_SHARED_LIB. On
# failure it reports the checkout it wanted and the command that creates it,
# rather than letting the caller die on `source: No such file`.

# The CONTRACT revision this repository is written against. It is raised
# whenever the pairing changes -- including when this side starts requiring a
# file the shared checkout did not used to carry, which is a breaking
# combination even though the shared side only gained something. The shared
# checkout must declare at least this revision; an older one is a loud stop,
# not a warning.
DOTFILES_SHARED_CONTRACT_REQUIRED=6

DOTFILES_SHARED_URL='https://github.com/PamuduW/dotfiles-shared'

_dotfiles_shared_is_checkout() {
	[[ -f "$1/CONTRACT" && -f "$1/scripts/lib/shared/tui/colors.sh" ]]
}

# Two spaces, the left edge every other line of a run prints at.
_dotfiles_shared_err() {
	printf '  Error: %s\n' "$*" >&2
}

dotfiles_shared_resolve() {
	local repo_root="$1"
	local candidate found='' contract
	local -a candidates=()

	[[ -n "${DOTFILES_SHARED_DIR:-}" ]] && candidates+=("$DOTFILES_SHARED_DIR")
	# Parameter expansion rather than dirname: this runs before a run has
	# proven anything about PATH, and an unresolvable helper here would look
	# like a missing checkout.
	candidates+=("${repo_root%/*}/dotfiles-shared" "$HOME/dotfiles-shared")

	for candidate in "${candidates[@]}"; do
		if _dotfiles_shared_is_checkout "$candidate"; then
			found="$(cd -- "$candidate" && pwd)"
			break
		fi
	done

	if [[ -z "$found" ]]; then
		_dotfiles_shared_err "no dotfiles-shared checkout found. Looked in:"
		# A string, not an associative array: on a Mac this can still be
		# running in the system's Bash 3.2.
		local seen='|'
		for candidate in "${candidates[@]}"; do
			# The sibling and the $HOME default are the same path when the
			# repository sits directly in $HOME; listing it twice reads as a
			# bug in the message rather than one place that was checked.
			[[ "$seen" == *"|$candidate|"* ]] && continue
			seen="$seen$candidate|"
			printf '    %s\n' "$candidate" >&2
		done
		printf '  Clone it beside this repository, then rerun:\n' >&2
		printf '    git clone %s %s\n' \
			"$DOTFILES_SHARED_URL" "${repo_root%/*}/dotfiles-shared" >&2
		return 1
	fi

	contract=''
	[[ -r "$found/CONTRACT" ]] && read -r contract <"$found/CONTRACT"
	contract="${contract//[[:space:]]/}"
	# At least, not exactly. A revision is raised when a consumer starts
	# needing something the shared tree gained, so a shared checkout ahead of
	# this repository is a superset and safe. Behind is the unsafe direction:
	# the files this repository loads are not there yet.
	#
	# Exact matching deadlocked a self-update. An Agentbot that predated a
	# raise could not start, so it could not run the gate that would have
	# pulled the newer Agentbot -- and the error told the operator to pull the
	# shared checkout, which was already current.
	if [[ ! "$contract" =~ ^[0-9]+$ ]]; then
		_dotfiles_shared_err "dotfiles-shared at $found has an unreadable CONTRACT."
		printf '    git -C %s pull\n' "$found" >&2
		return 1
	fi
	if ((contract < DOTFILES_SHARED_CONTRACT_REQUIRED)); then
		_dotfiles_shared_err "dotfiles-shared at $found is CONTRACT ${contract}, older than the ${DOTFILES_SHARED_CONTRACT_REQUIRED} this repository needs."
		printf '  Update the shared checkout, then rerun:\n' >&2
		printf '    git -C %s pull\n' "$found" >&2
		return 1
	fi

	DOTFILES_SHARED_ROOT="$found"
	DOTFILES_SHARED_LIB="$found/scripts/lib/shared"
	export DOTFILES_SHARED_ROOT DOTFILES_SHARED_LIB
}

# Resolve once per shell. Files that consume shared code call this rather than
# dotfiles_shared_resolve directly, because each of them can also be sourced on
# its own -- by a test, or by a caller that did not go through the loader.
dotfiles_shared_require() {
	[[ -n "${DOTFILES_SHARED_LIB:-}" ]] && return 0
	dotfiles_shared_resolve "$1"
}
