# shellcheck shell=bash
# The common Python libraries on a Mac, where APT is not there to install them.
#
# Homebrew has no formulae for most of them and refuses `pip install` into its
# own folders. They go to the user's own library folder instead, which python3
# reads by itself, so nothing Homebrew or Apple owns is written.
# --break-system-packages is what pip calls permission for that; with --user it
# does not touch the system packages.
#
# Only the libraries named here are installed or upgraded. Only ready-built
# wheels are accepted, so installing one never runs its build script.

# import name=package name; the same libraries as the @python group in
# packages.txt.
PYTHON_LIBS=(PIL=pillow lxml=lxml openpyxl=openpyxl docx=python-docx yaml=PyYAML
	requests=requests bs4=beautifulsoup4 jsonschema=jsonschema)

_python_libs_pip_install() {
	PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_NO_INPUT=1 python3 -m pip install --user \
		--break-system-packages --only-binary :all: --no-warn-script-location "$@"
}

# The packages python3 cannot import, one per line.
python_libs_missing() {
	python3 -P -c '
import importlib.util, sys
for entry in sys.argv[1:]:
    module, _, package = entry.partition("=")
    if importlib.util.find_spec(module) is None:
        print(package)
' "${PYTHON_LIBS[@]}"
}

# "name version" for each listed library in the user folder. One that came from
# somewhere else is not here, and is left alone.
_python_libs_user_versions() {
	python3 -P -c '
import importlib.metadata, re, site, sys
def plain(name):
    return re.sub("[-_.]+", "-", name).lower()
wanted = {plain(entry.partition("=")[2]) for entry in sys.argv[1:]}
found = importlib.metadata.distributions(path=[site.getusersitepackages()])
for line in sorted({f"{plain(d.name)} {d.version}" for d in found if plain(d.name) in wanted}):
    print(line)
' "${PYTHON_LIBS[@]}"
}

python_libs_install() {
	local listed
	local -a needed=()
	listed="$(python_libs_missing)" || return 1
	if [[ -z "$listed" ]]; then
		log_skip 'Python libraries already installed'
		return 0
	fi
	mapfile -t needed <<<"$listed"
	log_step "Install ${#needed[@]} Python library(ies) for this user"
	_run_quiet_command 'Python libraries' _python_libs_pip_install "${needed[@]}" || return $?
	listed="$(python_libs_missing)" || return 1
	if [[ -n "$listed" ]]; then
		log_warn "Python libraries still not importable: ${listed//$'\n'/, }"
		return 1
	fi
	log_ok "Python libraries installed: ${needed[*]}"
}

check_python_libs() {
	local versions
	if ! versions="$(_python_libs_user_versions 2>/dev/null)"; then
		printf 'Python libraries|unknown|—|%s\n' "$UPDATE_CHECK_UNKNOWN"
	elif [[ -z "$versions" ]]; then
		printf 'Python libraries|%s|—|%s\n' "$NOT_INSTALLED" "$UPDATE_CHECK_SKIP"
	else
		# The preview does not ask the index, so it does not claim to know.
		printf 'Python libraries|%d for this user|unchecked|%s\n' \
			"$(wc -l <<<"$versions")" "$UPDATE_CHECK_REFRESH_REQUIRED"
	fi
	return 1
}

upgrade_python_libs() {
	local before after changed
	local -a upgradable=()
	before="$(_python_libs_user_versions)" || return 1
	if [[ -z "$before" ]]; then
		log_skip 'No Python libraries in the user folder; skipping'
		upgrade_result_set skipped
		return 0
	fi
	mapfile -t upgradable < <(cut -d' ' -f1 <<<"$before")
	# Offline, `pip install --upgrade` keeps what is there and succeeds, which
	# would read as "already current". This question fails instead.
	_run_quiet_command 'Python package index' python3 -m pip index versions "${upgradable[0]}" || return $?
	_run_quiet_command 'Python libraries' _python_libs_pip_install --upgrade "${upgradable[@]}" || return $?
	after="$(_python_libs_user_versions)" || return 1
	if [[ "$after" == "$before" ]]; then
		log_skip 'Python libraries already current'
		upgrade_result_set already-current
		return 0
	fi
	changed="$(grep -Fxv -f <(printf '%s\n' "$before") <<<"$after" || true)"
	log_ok "Python libraries updated: ${changed//$'\n'/, }"
	upgrade_result_set updated
}
