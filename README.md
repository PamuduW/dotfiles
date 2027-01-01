# Bash dotfiles for WSL and macOS

An interactive setup and maintenance environment for Debian or Ubuntu under
WSL2 and for Apple Silicon Macs, built with Bash and GNU Stow.

## What you get

- A component-based installer with an execution plan and local health probes.
- Bash prompt, shared history, modern CLI defaults, and improved Readline.
- Stow-managed helper commands for Dotfiles, Git, WSL, and Codex Remote Control.
- Optional language runtimes, Docker and Portainer, developer tools, fonts, and
  coding-agent CLIs.
- Safe repository-first updates and one-command Dotfiles plus Agentbot
  maintenance.

## Requirements

- Debian or Ubuntu under WSL2, or an Apple Silicon Mac with
  [Homebrew](https://brew.sh) and a few of its packages; see
  [macOS](docs/installation.md#macos).
- Bash, Git, and network access for initial installation.
- `sudo` access for selected system components.
- A normal user-owned clone, conventionally at `$HOME/dotfiles`.

Windows Terminal configuration is provided under `windows/` for manual import.
It is not installed by Stow.

## Quick start

On a clean machine, one command does everything — it asks what to install,
obtains the repositories, opens the component selector, then installs and
updates:

```bash
curl -fsSL https://raw.githubusercontent.com/PamuduW/dotfiles/main/bootstrap.sh | bash
```

It asks first:

```text
What should this machine get?

  1) Dotfiles and Agentbot   (recommended)
  2) Dotfiles only
  3) Agentbot only
```

Dotfiles is cloned to `$HOME/dotfiles` and Agentbot to `$HOME/agentbot`; they
must stay siblings because `dotfiles full-update` resolves Agentbot that way.
An existing destination is reused when it is a clean checkout of the same
repository, and anything else stops the run with a report — nothing is ever
deleted or moved.

Before installation, bootstrap reuses a valid saved or environment GitHub
token. If neither is available, it opens the optional token screen: choose
**Save or replace**, enter a read-only token, confirm, then choose **Back**.
The token is saved outside the repositories and used by downloads in this same
run. You can skip it, but unauthenticated downloads may hit GitHub rate limits.

The selected setup then runs the Dotfiles component selector and execution
plan, the Dotfiles update, Agentbot's component selector and plan, and the
Agentbot update. A destination that cannot be used safely stops the run with a
report. The script also offers your memory vault, which it cannot guess: when
Agentbot is installed and no vault is configured, it asks for
the vault's Git URL or an existing folder (Enter skips), then sets it up with
its commit and push checks. The run ends with one Agentbot Doctor. What you
choose in Agentbot's selector holds for the whole bootstrap: the Agentbot update
that follows configures only those components and reports the rest. The
selectors shape this first run only: a later `dotfiles full-update` keeps every
component current. Backing out of Agentbot's selector skips its update and the
memory step too, and a failed Agentbot phase makes the script exit non-zero.

For a first-time memory setup, create an empty private GitHub repository and
enter its SSH or HTTPS URL at the bootstrap's vault prompt. Agentbot clones it,
initializes the vault, and configures this machine. Existing vaults clone normally;
repositories containing other files or history are rejected. Setup does not push
the initial commit; see [Set up Agentbot memory](#set-up-agentbot-memory).
For a GitHub SSH URL, setup first checks authentication, handles the first host
key confirmation, and offers to reuse or create an SSH key when needed. It shows
the public key for you to add to GitHub before retrying. See the
[SSH setup flow](docs/installation.md#github-ssh-for-the-memory-vault).

To read the script before running it, or on a machine that already has Git:

```bash
sudo apt-get install -y git
git clone https://github.com/PamuduW/dotfiles "$HOME/dotfiles"
"$HOME/dotfiles"/bootstrap.sh
```

To work with an existing checkout directly. The shared library is a separate
repository that this installer loads at runtime, and `bootstrap.sh` clones it
for you; clone it yourself when you are skipping bootstrap:

```bash
git clone https://github.com/PamuduW/dotfiles-shared "$HOME/dotfiles-shared"
cd "$HOME/dotfiles"
./install.sh
```

It is found beside this checkout, or at `$HOME/dotfiles-shared`, or wherever
`DOTFILES_SHARED_DIR` points. A missing one stops with the clone command rather
than a failure part-way through.

The interactive menu offers:

```text
Check status
Install Dotfiles
Update
Full update (Dotfiles + Agentbot)
Logs
Restow
GitHub token config
Libraries
Quit
```

Every public `dotfiles` command is reachable from the menu. Check status also
carries what `dotfiles doctor` reports: when a component needs attention it
lists which, and the command that fixes it.

Install Dotfiles checks the repository, opens the component selector, shows an
execution plan, and asks for confirmation. Git identity is off by default;
other registered components start selected. Dependencies such as Portainer
requiring Docker are enforced automatically.

The execution plan offers two ways to confirm:

| Key | Meaning |
|---|---|
| `c` | Install, skipping components that are already present |
| `x` | Install, reinstalling components that are already present |

`x` exists to repair a corrupted install without deleting things by hand. It
bypasses *presence* checks only ("lazygit is already installed"). It does not
bypass *content* checks — `/etc/wsl.conf`, `/etc/docker/daemon.json` and
`~/.bash_profile` compare what is on disk and rewrite when it differs, so they
already repair themselves and forcing them would only add churn and backups.

The same behaviour is available unattended as `dotfiles full-update --force`,
which reinstalls the components it finds already present. It carries the flag
across the restart a repository update triggers, so a forced run stays forced.

Git identity ignores `x` entirely: it reads answers the plan screen has already
collected.

After installation, open a new terminal or run:

```bash
source ~/.bashrc
```

Changes to `/etc/wsl.conf` require `wsl --shutdown` from Windows.

## Main commands

| Command | Behavior |
|---|---|
| `dotfiles` or `dotfiles menu` | Open the interactive boot menu on a TTY |
| `dotfiles status` | Show local component and repository state without fetching |
| `dotfiles doctor` | Show only components needing attention; exit nonzero when any do |
| `dotfiles update --dry-run` | Print the captured update report without applying updates |
| `dotfiles update` | Run the repository gate, then update every managed component after confirmation |
| `dotfiles full-update` | Update Dotfiles, run `agentbot full`, and perform postflight health checks (short form: `dotfiles fu`) |
| `dotfiles restow` | Reapply the `bash`, `bin`, and `readline` Stow packages |
| `dotfiles logs [--list\|--last]` | List retained action logs or print the newest |
| `dotfiles commands` | Print authoritative command and configuration metadata |
| `dotfiles packages` | Print component and apt-package metadata without probing |

For non-interactive installation, select stable component keys explicitly:

```bash
DOTFILES_COMPONENTS=system_packages,docker,portainer,dotfiles \
  ./install.sh --install
```

## Interactive Bash

The prompt runs one Git status check per refresh with optional index locks
disabled. It shows the branch or the first seven characters of a detached
commit, followed by `✚` for staged changes, `✱` for unstaged changes and
`?` for untracked files. A failed command adds `✗` and its exit code.

Cloud hints are off in each new shell. To try them in one terminal, run

```bash
DOTFILES_AZURE_LABEL=lab   # optional manual label
cloud-prompt on
cloud-prompt refresh       # after changing kubeconfig, context or namespace
cloud-prompt off
```

The prompt reads `AWS_PROFILE` (falling back to `AWS_DEFAULT_PROFILE`) and
the manual Azure label on each redraw. Only `on` and `refresh` run
`kubectl config view --minify` with a two-second timeout to capture the
local context and namespace. An unset namespace displays as `default`.
A failed read clears the old snapshot. Missing Kubernetes data and labels
outside the allowed set (1–96 ASCII letters, digits or `@._:/+-`) show as `?`.

All hints are unverified. A red `!PROD` highlights a separate `prod`,
`production` or `prd` token, ignoring case. Other names may also point to
production. Flags, credentials and changes in other terminals can make
the hints inaccurate. Verify the target before making changes.

Append `alert` to a long command in an interactive shell. A quoted label
is optional.

```bash
scripts/validate.sh; alert "Dotfiles checks"
```

The notification contains the label and exit code. The default label is
`Command finished`. Choose a label safe to display on the desktop. The
function never reads shell history and returns the original command's status.
If `notify-send` is missing or fails, the message appears in the terminal.

### GitLab credentials in existing sessions

Bash leaves the saved GitLab read token in Agentbot's private store. With
the updated GitLab reader, the next tool call picks up a replacement.
An explicit `GITLAB_MCP_READ_TOKEN` still takes priority. GitHub exports
are unchanged.

If an older shell automatically exported the token, run
`unset GITLAB_MCP_READ_TOKEN` in that shell before restarting your AI
client. Do the same in existing tmux panes you use to launch clients.
Reloading Bash alone preserves inherited variables. If new panes still
inherit an old value, check the tmux session and server environment
without printing credentials. Start a fresh server after saving your work.

### Task workspaces

From a project directory, run `task-shell ABC-123`. Use a short task name
starting with a letter or digit and containing only ASCII letters, digits,
hyphens or underscores (64 characters maximum). The first run opens a tmux
session named `task-ABC-123` with four plain shells in that directory.

| Window | Left pane | Right pane |
| --- | --- | --- |
| `ai-diff` | Start your preferred AI client | Review changes with `git diff` or `lazygit` |
| `checks-logs` | Run tests or builds | Follow logs or consult docs |

With default tmux keys, press **Ctrl+b**, release, then press **o** to
change panes, **n** to change windows, **z** to zoom or unzoom, or **d**
to detach. Use `tmux ls` to list sessions. Run the same command from the
original directory to resume, including from another tmux session. The
launcher preserves renamed windows, closed panes and running commands.
Use another task name for a different directory.

Sessions last while the tmux server runs. Closing all panes or shutting
down WSL ends them. A session shares the working tree and can retain
earlier environment variables. Verify the target before cloud operations.
Without tmux, the command leaves you in your current shell.

### Offline practice

Use `lab-shell` in a terminal for a disposable Bash session. The prompt
shows `[offline lab]`. Type `exit` to discard the session. For a single
command, pass the program and arguments explicitly.

```bash
lab-shell bash -n < script.sh
lab-shell shellcheck - < script.sh
printf '{"replicas":2}\n' | lab-shell jq .replicas
lab-shell kubectl version --client
```

Each invocation starts in a fresh `/lab` home with a separate network
namespace and read-only system tools from `/usr/bin`, `/usr/lib`,
`/usr/lib64` and `/usr/share`. It has a private temporary directory and
process namespace. It does not mount your checkout, home, Windows drives
or Docker socket. Host profiles, MCP registrations and service credentials
are unavailable through their usual files and environment variables.
Only the terminal type is copied from the caller's environment.

Use synthetic data for offline exercises. The calling shell still handles
expansions, arguments and redirections. Keep secrets out of them. This
shares the host kernel, terminal streams and machine resources. Avoid
untrusted code. Live cloud, cluster and AI sessions belong outside this
lab. Existing shells and clients keep their current access.

On Linux this requires a merged-/usr layout with `/usr/lib64`, Bubblewrap at
`/usr/bin/bwrap`, Python 3 and working namespaces. Interactive use also
needs `script` from util-linux. Setup errors stop the command. There is
no fallback to running it on the host.

On a Mac, `lab-shell` and `cloud-lab` use one throwaway container in the
Linux virtual machine behind Docker. Set it up once while online:

```bash
colima start          # or start the Docker you already use
cloud-lab --setup     # builds the image; again when an update asks for it
```

The container has no network, no host files, a read-only system, no
privileges and an unprivileged user. `/lab` and `/tmp` are in memory and go
with it. The recipe in `scripts/lab/Dockerfile` pins the base image and the
checksums of kubectl and Helm. The tools are the Linux ones from that image,
so their versions can differ from the Mac's. If Docker is stopped, is on
another machine or has no lab image, nothing runs. Docker's virtual machine
itself can see your home folder; the container cannot.
`cloud-lab --verify` stays on Linux.

### Practice Kubernetes and cloud troubleshooting

The Stow `bin` package includes `cloud-lab`. It uses the same
isolation prerequisites as `lab-shell` above. It starts a fresh offline
terminal with a fictional Orders incident. No cluster or account is needed.
After updating, run `dotfiles restow`. If you already have a separate
`~/bin/cloud-lab` link, inspect it and move it aside first.

```bash
cloud-lab --list
cloud-lab ports --preview
cloud-lab ports
```

Inside the lab, compare `pod.yaml` and `service.yaml`. Change one value
with `nano service.yaml` and run `check`. Type `coach` to print the original
case and a tutoring prompt for you to paste into chat. Your edits stay
out of the prompt. Type `exit` to discard the session.

| Try | Practice |
|---|---|
| `ports`, `selectors`, `readiness` | Service routing and rollout failures |
| `kube-pull` | Diagnose a private image pull after a namespace move using Secret metadata only |
| `helm` | Compare defaults and a values override |
| `eks`, `eks-pull` | Separate S3 workload access from ECR image pulls |
| `gke`, `gke-pull` | Separate Cloud Storage access from Artifact Registry pulls |

Use `cloud-lab random --level 3` for a challenge. Level 1 gives hints,
level 2 leaves you to find the fault, and level 3 asks you to choose a
recovery test with `check 1` or `check 2`. Add `--include-gke` to opt into
GKE for random or daily practice. Use the named command from a preview
to repeat the same exercise.

#### Compare three image pull failures

Run each exercise separately. Type `exit` before starting the next one.

```bash
cloud-lab kube-pull --level 3
cloud-lab eks-pull --level 3
cloud-lab gke-pull --level 3
```

All three show `ImagePullBackOff`. Before editing, identify who needs access,
which resource they need and the evidence for the failure. After editing,
run `check` to see the recovery choices. Explain why the other test could
pass while the new Pod is still stuck. Drop `--level 3` for hints.

For a debrief, compare the [Kubernetes namespace requirement](https://kubernetes.io/docs/tasks/configure-pod-container/pull-image-private-registry/),
[ECR permissions for EKS worker nodes](https://docs.aws.amazon.com/AmazonECR/latest/userguide/ECR_on_EKS.html)
and [GKE node service account checks](https://docs.cloud.google.com/kubernetes-engine/docs/troubleshooting/image-pulls).
The labs use fictional metadata and policy excerpts. No credential values
or real registry requests are needed.

#### Daily practice and isolation

`cloud-lab daily --preview` asks the installed Cloud Coach skill at
`~/.codex/skills/cloud-coach/scripts/review.py` for the next topic and
level. Only daily mode reads the schedule. Run `cloud-lab daily` to
practice or `cloud-lab daily --coach` for a prompt. Labs never record
scores. Complete a separate Cloud Coach review to advance. Named cases
and random practice work without the skill.

The checker accepts a specific repair to the supplied text. It cannot
validate arbitrary YAML or live permissions. `cloud-lab helm --preview`
reports whether rendering is available. The lab mounts the Linux amd64
Helm v4.1.3 binary read-only from
`~/.cache/dotfiles/cloud-lab/helm` only when its digest matches the pin
in `scripts/cloud_lab.py`. Otherwise it checks the edit statically.
The launcher downloads nothing.

Optional `cloud-lab --verify` requires standalone Codex at
`~/.local/bin/codex`. It checks the offline prompt, MCP list and
isolation. Normal practice does not mount this binary or sign in.

## Component summary

The registry contains 36 components. Setup selects 35 by default and leaves Git identity unchecked.
A Mac is offered all but WSL configuration and the separate GitHub CLI, which
Homebrew installs with the system packages there.

| Area | Components |
|---|---|
| Base system | system packages, Python packages, PowerShell, WSL configuration |
| Languages | Go through asdf, Node.js and npm through nvm, direnv |
| Containers | Docker Engine, Portainer CE LTS, lazydocker |
| Developer tools | Graphify CLI, Boost CLI, lazygit, Kubeconform, TFLint, zizmor, Trivy, Infracost, Chrome headless shell, Ubuntu Sans Mono fonts |
| Writing and documents | Vale, CSpell, markdownlint-cli2, Mermaid CLI, yt-dlp |
| Agent CLIs | Cursor, standalone Codex, Claude, Antigravity, Playwright CLI and Terraform MCP server |
| Desktop apps (WSLg) | Obsidian |
| Shell and Git | Stow packages, GitHub CLI, Git identity, Git credentials/submodule defaults |

Obsidian installs from its official amd64 `.deb`, verified against the SHA-256
GitHub publishes for it, and opens on the Windows desktop through WSLg (from the
Start menu or by running `obsidian`). The install is skipped when the session has
no GUI display, and an Obsidian installed another way is left alone. Full update
keeps it current once it is installed.

The **GitHub CLI (gh)** component installs the latest verified upstream
release in `~/.local/bin/gh`. The system packages keep the APT copy at
`/usr/bin/gh`. Select GitHub CLI in `dotfiles menu --install` to add it to
an APT-only machine. `dotfiles fu` [maintains an existing verified local copy](docs/updates.md#user-local-github-cli).
Set `DOTFILES_MANAGE_GH=0` to skip local installation and updates.

Lazygit and lazydocker install in `~/.local/bin`. Updates require a matching
Dotfiles checksum receipt; existing installations elsewhere, including legacy
`/usr/local/bin` copies, are preserved. To switch to a managed installation,
first remove or move the old copy yourself, then reinstall from the menu.

The Antigravity CLI (`agy`) installs from the release manifest its own
installer reads, verified against the SHA-512 digest in that manifest. Dotfiles
does not run the vendor one-liner or `agy install`: both append a PATH export
to `~/.bashrc` and `~/.profile`, and `~/.bashrc` is a Stow link into this
repository, so the write would land in the checkout. `~/.bashrc` already puts
`~/.local/bin` on PATH. If you ran the one-liner by hand, remove the
`# Added by Antigravity CLI installer` block from `bash/.bashrc`.

The exact keys, dependencies, defaults, and descriptions are available through
`dotfiles packages` and documented in [Component lifecycle](docs/components.md).

The `ubuntu_sans_mono_fonts` component installs the latest official Canonical
Ubuntu Sans Mono static TTFs in `~/.local/share/fonts/ubuntu-sans-mono`, with
SHA-256 verification. In WSL it also installs and registers them for the current
Windows user, so desktop VS Code and Windows Terminal can use them without
administrator access. Restart those apps if the font is not immediately listed.
If Windows interop is unavailable, WSL installation still works; install the
font on Windows manually or rerun the component after enabling interop. Windows
installation errors are reported and can be retried by rerunning the component.
Windows updates use versioned filenames so loaded font files need not be
overwritten. Previous Windows font files and extra WSL font files are retained.

This replaces the former Monaspace component. Existing Monaspace files are left
in place, but are no longer installed or updated. Ubuntu Sans Mono is the
original, unpatched family and does not include Nerd Fonts icons. The Windows
Terminal template uses it; importing that template remains a manual step.

## Codex CLI migration

Dotfiles installs the standalone Codex CLI and preserves external or shadowed
commands until an explicit verified migration is authorized. See [Codex and
Remote Control](docs/codex-and-remote-control.md) for ownership states,
non-interactive authorization, and safety boundaries.

## Common workflows

### Inspect before changing anything

```bash
dotfiles status
dotfiles doctor
dotfiles update --dry-run
```

### Repair only Stow links

```bash
dotfiles restow
```

### Maintain Dotfiles and Agentbot

```bash
dotfiles full-update
```

The command re-applies the components the probes report as already applied
(leaving version upkeep to the update steps), updates every managed component,
verifies the resolved installed checkouts, runs `agentbot full` (Agentbot's one
update pass once installed), and finishes with both Doctors. It closes on a
timing block naming each of its sections. Install/update failures or failed
health checks turn the final line into "needs attention". Agentbot Doctor
warnings end with "completed with warnings" and keep a successful exit status.
"Dotfiles checks passed" covers Dotfiles components; Agentbot reports its own
health separately.

The Agentbot phase reapplies its declared CLI settings, including Cursor's
`approvalMode: "unrestricted"` for automatic command approval. Agentbot owns
these settings; Dotfiles installs and updates the Cursor executable.

Only `dotfiles full-update` (and the bootstrap) reach this end state. The
narrower menu entries do only their part: Dotfiles **Install** installs the
components you pick, Dotfiles **Update** runs the update steps, Agentbot
**Install** installs its selected components, and Agentbot **Update** runs its
update pass; none of them runs the other product or the postflight Doctors.

### Set up Agentbot memory

For a new user's first laptop, create a new vault through Agentbot:

1. Set the user's Git name and email, and make sure Git can authenticate to
   their GitHub account.
2. Create an empty private `agent-memory` repository in that account. Leave
   the README, license, and `.gitignore` options unchecked. Do not clone it
   manually.
3. Enter its URL at the one-command installer's memory prompt and accept the
   default destination. If installation is already complete, open Agentbot's
   **Memory** menu and choose **6. Clone a vault**.
4. For the clone option, enter
   `git@github.com:YOUR_GITHUB_USERNAME/agent-memory.git` as the remote URL and
   `/home/YOUR_WSL_USERNAME/agent-memory` as the destination.
   Replace both usernames with the new user's values. An HTTPS URL also
   works when Git authentication is configured.
5. In the menu, review and confirm the preview. Agentbot creates the memory structure,
   makes the first local commit, and configures this machine. Setup does not
   push to GitHub.
6. Push the first commit and check the vault:

   ```bash
   git -C "$HOME/agent-memory" push -u origin main
   agentbot memory status
   agentbot memory validate
   ```

Choose the Memory menu option that matches the current state:

| Option | When to use it |
|---|---|
| **5. Use an existing checkout** | An initialized Agentbot memory vault is already cloned on this machine. |
| **6. Clone a vault** | A vault or an empty repository exists on GitHub. Agentbot clones it, initializes it if empty, and configures it. |
| **7. Create a new vault** | Starting memory for the first time, with an optional remote repository for sync. |

Only repositories with no Git refs and no working files are initialized by
the clone option. A README, license, `.gitignore`, or existing history requires
an already initialized vault. If you already cloned an empty repository manually,
keep that checkout and choose another unused local destination for **6** or **7**.
Both options refuse a nonempty destination, including a folder containing only
`.git`. Adjust the push command to match the location you choose.

Keep the vault on the Linux filesystem under the user's home, outside other
Git repositories. Use a location such as `~/agent-memory`, rather than `/`,
the home directory itself, or a Windows drive under `/mnt/c`.

Run `agentbot boot` inside each project repository that needs project memory.
With a configured vault, boot discovers the available agent CLIs, lets you
choose clients, previews their memory hooks and MCP files, and configures them
in that same command. Approve native workspace/tool trust in each client when
prompted. All projects use the shared vault; no extra memory setup command is
needed per project. Later `dotfiles fu` runs maintain the integrations already
enrolled in registered workspaces. Rerun boot to add a client or set up a new
workspace; updates do not silently enroll newly detected clients.
See the [Agentbot memory guide](https://github.com/PamuduW/agentbot#memory-vault)
for CLI setup, sync, and proposal review.

### Prepare research prompts and switch chats

The Stow `bin` package includes `ai-brief`. It uses system Python 3 and
prints a prompt for you to review and paste into an approved chat. It
doesn't contact a model, save a summary or change the clipboard.

```bash
ai-brief research "How do Helm values files override chart defaults?"
ai-brief compare "Argo CD and Flux for a small Kubernetes lab"
ai-brief handoff
```

Use non-sensitive questions. Shell history and process listings can retain
arguments. For a handoff, paste the prompt into the current chat, review
the generated summary, then take that summary to the next session.

In a trusted Git checkout with a commit, add `--repo` to any of these
commands to include the full commit ID, local time, clean or dirty state
and a copyable `ai-brief resume` command. Only share this information
where approved. The stamp also contains short hashes of the checkout
path, branch reference and Git status. These can link related sessions.

Run the original resume command in the intended checkout. Exit code 0
means clean Git metadata matched. Code 1 means the checkout changed or
is dirty. Inspect relevant edits before continuing. The stamp cannot
verify file contents, ignored files or external evidence. Code 2 means
invalid arguments or unavailable Git context.

#### Draft an incident update

After triage in an approved chat, run `ai-brief incident` and paste the
printed prompt into that conversation. Keep logs and ticket details out
of the command line. This mode takes no arguments and reads no Git data.

For practice, give the chat this synthetic example first.

> At 09:05 UTC the QA smoke job received HTTP 503 and exited 1. Cleanup
> then failed. At 09:12 UTC a corrected Helm template rendered locally.
> No deployment or second smoke test is recorded.

Check that the draft leads with the failed QA check, keeps customer impact
unknown and requests a fresh smoke result against the intended release.
Review it before sharing. The command prints a prompt and leaves your
clipboard and ticket untouched.

#### Turn an answer into a learning note

After researching a public topic, run `ai-brief note` and paste the printed
prompt into the same chat. It takes no topic, transcript or `--repo` option.
The model drafts a Markdown note from the conversation. Check that the links
support the claims, the version matches your use case and any verification
date reflects a real check. Keep unanswered questions visible.

To keep the note, manually copy the Markdown inside the code block into a
new note in your chosen Obsidian vault. Keep the opening `---` on the first
line. Search for a phrase from the title or a tag to check retrieval.
The CLI never opens a vault or saves the answer.

#### Keep two handoffs in the same checkout separate

Use `ai-brief handoff --task DEMO-1 --repo`. Give the next chat the
reviewed summary. Inspect the original printed command, then append
`--task DEMO-1` yourself when running it in the intended checkout.
Choose the name independently from your task list or `task-shell` session.
Copying the name from the handoff defeats the check.

Names are case-sensitive and visible in the prompt, stamp and possibly
shell history. Use 1–64 ASCII letters, digits, underscores or hyphens,
starting with a letter or digit. Without `--repo`, the name only guides
the summary. No tmux session is required.

A labeled stamp (`v2`) requires `--task` on resume. A different name
returns 1 before Git checks. A missing name or supplying one for an
unlabeled stamp (`v1`) returns 2. Existing unlabeled commands still work.
Use the updated CLI at both ends for labeled stamps. A matching name
cannot verify the summary or prove the task was completed.

#### Installation

After updating an existing installation, run `dotfiles restow`. If
`~/bin/ai-brief` already links to a separate script, inspect the link
and move it aside before restowing. Stow preserves conflicting links.

### Start optional services

Fresh or migrated Portainer containers are left stopped:

```bash
dpot          # Start (also: dpot start)
dpot stop     # Stop (also: dpotstop)
```

Unknown commands and extra arguments are rejected. Docker start/stop failures
return a non-zero status.

`dpot` shows the setup token before the URL when it appears in Portainer's
current startup logs. Paste it into the first-time setup screen. It waits up
to five seconds for startup logs; if they are unavailable or still incomplete,
it prints `docker logs portainer` as the fallback. It does not save the token.
Portainer needs this one-time token only before an administrator is created;
see the [setup token FAQ](https://docs.portainer.io/faqs/installing/setup-token).

Codex Remote Control accepts explicit start/stop actions:

```bash
codex-rc start
codex-rc stop
```

Claude Remote Control starts automatically after Claude CLI setup. Dotfiles
does not ship a separate lifecycle helper for it.

Treat Codex pairing values as terminal-only secrets. Do not redirect, log,
save, commit, screenshot, or paste them into chat.

### Keep a Windows laptop awake

On WSL, `keep-awake` stops Windows from sleeping, turning the display off or
starting the screen saver until you press Ctrl+C. It needs Windows programs to
be available in WSL. Linux and macOS do not get the command.

```bash
keep-awake       # nudge every 60 seconds
keep-awake 30
```

It asks Windows to stay awake and presses F15, a key almost nothing uses, to
reset the idle timer. Windows returns to normal when it stops.

On a work laptop, the screen saver may be your company's idle lock. Check that
its policy allows this, and lock the screen yourself with Win+L when you leave.

### Add an existing nested repository as a submodule

```bash
git sub add path/to/repository
```

The Stow-managed Git wrapper prevents `git add --all` and editor Commit All
from silently staging undeclared nested repositories as gitlinks. Git aliases
that expand to `commit`, `add`, `clone`, or `sub add` use the same guards.
See the [Git wrapper contract](docs/git-wrapper.md).

## Setup reviews

`reviews/` holds the reports `agentbot setup-review` files: an agent CLI
reviews Dotfiles, Agentbot, the shared library and the skill sources
read-only, and Agentbot commits `reviews/review_<stamp>_<scope>.md` with a line
in `reviews/review_log.md` to the `development` branch. Paths and names in a
report are replaced with placeholders such as `/home/{user}`. After reading a
review, delete its file and mark its log line `reviewed`. The installer never
reads or writes this folder.

## Documentation

- [Technical documentation index](docs/README.md)
- [Architecture](docs/architecture.md)
- [Components](docs/components.md)
- [Installation](docs/installation.md)
- [Updates](docs/updates.md)
- [Git wrapper](docs/git-wrapper.md)
- [Codex and Remote Control](docs/codex-and-remote-control.md)
- [Security](docs/security.md)
- [Development and validation](docs/development.md)
- [Troubleshooting](docs/troubleshooting.md)
- [Package policy](packages/README.md)
- [WSL command reference](WSL_COMMANDS.md)

## Development

Work in the development checkout rather than the installed operational clone.
Run the complete gate before handoff:

```bash
./scripts/validate.sh
```

The gate covers syntax, ShellCheck, formatting, JSON, shared-library drift,
whitespace, and every shell test. See [Development and
validation](docs/development.md) for focused commands and ownership rules.
