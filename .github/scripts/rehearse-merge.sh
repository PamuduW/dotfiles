#!/usr/bin/env bash
# Rehearse a merge of development into main, on a throwaway machine.
#
#   rehearse-merge.sh upgrade   set up today's published main, then update to
#                               what main would be after the merge
#   rehearse-merge.sh fresh     set up a new machine as if merged already
#
# The installers accept only their real addresses, so those stay. Git is told,
# for these four repositories alone, to find github.com on this machine, where
# a small server holds copies whose main can move. GitHub itself is only read.
set -euo pipefail

mode="${1:?upgrade or fresh}"
[[ "$mode" == upgrade || "$mode" == fresh ]] || exit 64
if [[ "${GITHUB_ACTIONS:-}" != true && ! -e /.dockerenv ]]; then
	echo 'This changes system settings and accounts. Use a throwaway machine.' >&2
	exit 64
fi
mac=0
[[ "$OSTYPE" != darwin* ]] || mac=1
repos=(dotfiles-shared dotfiles agentbot agentbot_skills)
# Not under a link, as the Mac's own temporary folder is, and on GitHub's Linux
# not in the runner's folder, which the new user cannot enter.
parent=/tmp
if ((mac)); then parent="$RUNNER_TEMP"; fi
work="$(mktemp -d "$parent/rehearsal.XXXXXX")"
chmod 755 "$work"
cd "$work"
failed=0
ok() { printf 'ok - %s\n' "$1"; }
bad() {
	printf 'not ok - %s\n' "$1"
	failed=1
}
check() { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1: $2"; fi; }
root() { if ((EUID == 0)); then "$@"; else sudo --preserve-env=GITHUB_TOKEN,DOTFILES_COMPONENTS "$@"; fi; }

display=()
if ((mac)); then
	home="$work/fresh home"
	mkdir "$home"
	shell=(/opt/homebrew/bin/bash -lic)
	# What a new window starts with: no Homebrew and no GNU tools on PATH.
	as_user() {
		env -u HOMEBREW_PREFIX -u XDG_CONFIG_HOME PATH=/usr/bin:/bin:/usr/sbin:/sbin \
			HOME="$home" NO_COLOR=1 BOOTSTRAP_SELECTION=1 "$@" </dev/null 2>&1
	}
else
	# GitHub's image puts its own tools in new homes and on PATH. Start clean.
	mkdir "$work/skel"
	cp /etc/skel/.bashrc /etc/skel/.profile "$work/skel"
	root useradd -m -k "$work/skel" -s /bin/bash op
	for tool in gh node npm npx; do
		while found="$(type -P "$tool")"; do root rm -f "$found"; done
	done
	echo 'op ALL=(ALL) NOPASSWD:ALL' | root tee /etc/sudoers.d/op >/dev/null
	home=/home/op
	# Not a login shell: Debian's ~/.profile adds ~/.local/bin a second time.
	shell=(/bin/bash -ic)
	# A session of its own, so that nothing finds a terminal to ask.
	# GitHub's image sets NVM_DIR for everybody, to the text $HOME/.nvm.
	as_user() {
		root runuser -u op -- env -u NVM_DIR -u XDG_CONFIG_HOME -u XDG_DATA_HOME -u XDG_STATE_HOME -u XDG_CACHE_HOME \
			-u XDG_RUNTIME_DIR HOME="$home" USER=op LOGNAME=op PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
			NO_COLOR=1 BOOTSTRAP_SELECTION=1 "${display[@]}" setsid --wait "$@" </dev/null 2>&1
	}
fi

# --- the copies and their server ---------------------------------------------

mkdir -p "$work/web/PamuduW"
for repo in "${repos[@]}"; do
	git clone -q --bare "https://github.com/PamuduW/$repo" "$work/web/PamuduW/$repo"
done
# Everything a person gets by accepting the menu, except what cannot run here:
# a Docker service in a container, and a virtual machine on GitHub's Macs.
mkdir "$work/source"
for repo in dotfiles-shared dotfiles; do
	git clone -q -b development "$work/web/PamuduW/$repo" "$work/source/$repo"
done
# shellcheck disable=SC2016  # Evaluated by the new shell.
components="$("$BASH" -c '
	source "$1/scripts/lib/components/registry.sh"
	for key in "${COMP_KEYS[@]}"; do
		[[ " $2 " == *" $key "* ]] || printf "%s," "$key"
	done' _ "$work/source/dotfiles" "git_identity ${REHEARSAL_WITHOUT:-}")"
export DOTFILES_COMPONENTS="${components%,}"
bare() { git -c safe.directory='*' -C "$work/web/PamuduW/$1" "${@:2}"; }
export GIT_AUTHOR_NAME=Rehearsal GIT_AUTHOR_EMAIL=rehearsal@example.invalid
export GIT_COMMITTER_NAME=Rehearsal GIT_COMMITTER_EMAIL=rehearsal@example.invalid
merge_all() {
	local repo tree commit
	for repo in "${repos[@]}"; do
		! bare "$repo" merge-base --is-ancestor development main || continue
		# As the runbook merges: always a merge commit, never a fast-forward.
		tree="$(bare "$repo" merge-tree --write-tree main development)" || {
			echo "$repo: development does not merge into main without conflicts" >&2
			exit 1
		}
		commit="$(bare "$repo" commit-tree "$tree" -p main -p development -m 'Rehearsed merge')"
		bare "$repo" update-ref refs/heads/before-merge main
		bare "$repo" update-ref refs/heads/main "$commit"
	done
}
# What `git revert -m 1` of each merge gives: the files from before it.
revert_all() {
	local repo commit
	for repo in "${repos[@]}"; do
		bare "$repo" rev-parse --quiet --verify before-merge >/dev/null || continue
		commit="$(bare "$repo" commit-tree 'before-merge^{tree}' -p main -m 'Rehearsed revert')"
		bare "$repo" update-ref refs/heads/main "$commit"
	done
}
wanted() { bare "$1" rev-parse main; }
openssl req -x509 -newkey rsa:2048 -nodes -days 2 -subj /CN=github.com \
	-keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
cat >"$work/server.py" <<'PY'
import http.server, os, ssl, subprocess, sys
folder, work = sys.argv[1:]


class Git(http.server.BaseHTTPRequestHandler):
    """Hands each request to `git http-backend`, which only lets Git read."""

    def answer(self):
        path, _, query = self.path.partition("?")
        path = path.replace(".git/", "/", 1)
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        env = {
            "PATH": os.environ["PATH"], "GIT_PROJECT_ROOT": folder, "GIT_HTTP_EXPORT_ALL": "1",
            "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "safe.directory", "GIT_CONFIG_VALUE_0": "*",
            "REQUEST_METHOD": self.command, "PATH_INFO": path, "QUERY_STRING": query,
            "CONTENT_TYPE": self.headers.get("Content-Type", ""), "CONTENT_LENGTH": str(len(body)),
            "HTTP_CONTENT_ENCODING": self.headers.get("Content-Encoding", ""),
            "GIT_PROTOCOL": self.headers.get("Git-Protocol", ""),
        }
        reply = subprocess.run(["git", "http-backend"], input=body, env=env, stdout=subprocess.PIPE).stdout
        head, _, data = reply.partition(b"\r\n\r\n")
        headers = dict(line.split(": ", 1) for line in head.decode().split("\r\n") if ": " in line)
        self.send_response(int(headers.pop("Status", "200").split()[0]))
        for name, value in headers.items():
            self.send_header(name, value)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    do_GET = do_POST = answer


server = http.server.ThreadingHTTPServer(("127.0.0.1", 443), Git)
context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain(f"{work}/cert.pem", f"{work}/key.pem")
server.socket = context.wrap_socket(server.socket, server_side=True)
server.serve_forever()
PY
python="$(command -v python3)"
start_server() {
	root "$python" "$work/server.py" "$work/web" "$work" >/dev/null 2>"$work/server.log" &
	local n
	for ((n = 0; n < 50; n++)); do
		curl -ksf --resolve github.com:443:127.0.0.1 https://github.com/PamuduW/dotfiles/HEAD >/dev/null && return 0
		sleep 0.2
	done
	cat "$work/server.log"
	return 1
}
stop_server() { root pkill -f "$work/server.py"; }
trap 'stop_server || true' EXIT
start_server
git_system="$(command -v git)"
if ((mac)); then git_system=/opt/homebrew/bin/git; fi
for repo in "${repos[@]}"; do
	for address in "https://github.com/PamuduW/$repo" "https://github.com/PamuduW/$repo.git"; do
		root "$git_system" config --system "http.$address.curloptResolve" 'github.com:443:127.0.0.1'
		root "$git_system" config --system "http.$address.sslVerify" false
	done
done

# --- helpers over the installed copy -----------------------------------------

head_of() { git -c safe.directory='*' -C "$home/$1" rev-parse HEAD; }
at_wanted() {
	local repo
	for repo in dotfiles-shared dotfiles agentbot; do
		check "$1: $repo is at the expected commit" "$(head_of "$repo")" "$(wanted "$repo")"
		check "$1: $repo is clean" "$(git -c safe.directory='*' -C "$home/$repo" status --porcelain)" ''
	done
}
# A command as a person types it, in a new window.
# shellcheck disable=SC2016  # Evaluated in the new shell.
# shellcheck disable=SC2329  # Called through run.
typed() { as_user "${shell[@]}" '"$@"' _ "$@"; }
# shellcheck disable=SC2329  # Called through run.
dotfiles() { typed dotfiles "$@"; }
# run LABEL EXPECTED-STATUS COMMAND...
run() {
	local label="$1" expected="$2" rc=0
	shift 2
	echo "== $label"
	"$@" >"$work/last.log" || rc=$?
	cat "$work/last.log"
	if [[ "$expected" == any-failure ]]; then
		if ((rc)); then ok "$label stops ($rc)"; else bad "$label did not stop"; fi
	else
		check "$label ends with $expected" "$rc" "$expected"
	fi
}
bootstrap() {
	bare dotfiles show main:bootstrap.sh >"$work/bootstrap.sh"
	chmod 755 "$work/bootstrap.sh"
	run "$1" 0 typed bash "$work/bootstrap.sh"
	for phase in 'dotfiles install' 'dotfiles update' 'agentbot install' 'agentbot update'; do
		if grep -Eq "^[[:space:]]+[0-9]+m [0-9]+s[[:space:]]+$phase$" "$work/last.log"; then ok "$1: $phase"; else bad "$1: $phase"; fi
	done
}

# --- the rehearsal -----------------------------------------------------------

if [[ "$mode" == fresh ]]; then
	merge_all
	bootstrap 'a new machine'
	at_wanted 'a new machine'
	bootstrap 'the same again'
	at_wanted 'the same again'
else
	# As on a machine in use: with an identity, and a desktop for Obsidian. An
	# update ends well only when nothing is missing.
	as_user git config --global user.name 'Rehearsal'
	as_user git config --global user.email 'rehearsal@example.invalid'
	display=(DISPLAY=:0)
	bootstrap "today's main"
	at_wanted "today's main"
	merge_all

	# Work of the operator's that an update must not touch.
	as_user /bin/bash -c "echo 'my note' >>'$home/dotfiles/README.md'"
	before="$(head_of dotfiles)"
	run 'an update over local changes' any-failure dotfiles full-update
	check 'local changes stay' "$(tail -1 "$home/dotfiles/README.md") $(head_of dotfiles)" "my note $before"
	as_user git -C "$home/dotfiles" checkout -q -- README.md

	as_user git -C "$home/dotfiles" checkout -q --detach
	run 'an update of a detached checkout' any-failure dotfiles full-update
	check 'a detached checkout stays' "$(head_of dotfiles)" "$before"
	as_user git -C "$home/dotfiles" checkout -q main

	stop_server
	run 'an update while offline' any-failure dotfiles full-update
	check 'offline changes nothing' "$(head_of dotfiles)" "$before"
	start_server

	run 'the update after the merge' 0 dotfiles full-update
	at_wanted 'after the update'
	run 'the next update' 0 dotfiles full-update
	at_wanted 'after the next update'

	revert_all
	run 'the update after a revert' 0 dotfiles full-update
	at_wanted 'after the revert'
fi

run 'status' 0 dotfiles status
if grep -Eq '(^|[^0-9])0 need attention' "$work/last.log"; then ok 'nothing needs attention'; else bad 'status'; fi
run 'Agentbot doctor' 0 typed agentbot doctor
# shellcheck disable=SC2016  # Evaluated in the new shell.
repeated="$(as_user "${shell[@]}" 'printf "%s\n" "$PATH" | tr : "\n" | sort | uniq -d' | grep '^/' || true)"
check 'no folder is twice on PATH' "$repeated" ''
exit "$failed"
