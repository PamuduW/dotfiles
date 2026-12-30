# Update lifecycle

## Commands

```bash
dotfiles status
dotfiles update --dry-run
dotfiles update
dotfiles full-update
dotfiles doctor
```

`status` and `doctor` are local and read-only. `update --dry-run` prints the
captured update report and stops before downstream changes. `update` performs
the repository gate and, after confirmation, applies every managed update.

## Repository gate

Install and update use the same repository service. It validates the checkout
and upstream, records dirty paths, fetches `origin`, and classifies ahead,
behind, and diverged state.

**Every repository this checkout depends on is gated together, before any
work.** The shared library goes first, because this installer loads its
terminal stack, token storage and repository machinery from
[`dotfiles-shared`](https://github.com/PamuduW/dotfiles-shared); this
repository follows. Only the checkouts actually present are gated. Both appear
in the update report as `shared repo` and `dotfiles repo`.

One gate rather than one per repository, and up front rather than when each is
first needed: you learn everything that will move before anything moves, and a
change costs one restart instead of one per repository. Whichever repository
stops is the one reported.

- A clean strictly-behind branch may be pulled with `--ff-only` after approval.
- A successful pull stops old-process work and requests or performs a bounded
  restart from the updated checkout.
- Dirty, ahead, and diverged replacement requires approval and recoverable Git
  preservation.
- Replacement stashes tracked and untracked changes and creates a recovery
  branch for local commits before resetting.
- Ignored files are not cleaned.
- An unexpected origin or non-origin upstream fails closed.

## Managed updates

The update report separates installed, available, and action. Remote checks run
through bounded helpers so one stalled tool does not freeze the full report.
Managed update modules cover apt, user-local GitHub CLI, Graphify, Boost, Kubeconform, TFLint, zizmor, Vale, yt-dlp, Trivy, Infracost,
Chrome headless shell, Node.js, npm,
markdownlint-cli2, CSpell, Mermaid CLI, Playwright CLI, Cursor, Codex, Claude, Antigravity,
lazygit, lazydocker, Go, Ubuntu Sans Mono fonts, Obsidian, and repository state.
A step runs only where its component is available.

On a Mac, Homebrew replaces the apt step. It refreshes the index, then upgrades
only the packages listed in `packages/packages-macos.txt`, by name, including
ones you installed yourself. Packages you pinned stay as they are, nothing is
cleaned up, and `sudo` is not used. Homebrew may still upgrade a package that
depends on one of these. A separate step upgrades the Python libraries Dotfiles
lists, if they are in your own library folder. The preview does not look up newer
versions, so it shows them as unchecked.

Node and npm run before the npm CLI tools. The npm upgrade and retry
instruction use one target lookup during apply. The summary retains the
preview snapshot except that it reads back GitHub CLI, Node and npm after a successful
upgrade or recovery. Normal setup keeps an existing
Node 24 or newer. Updates require an installed nvm default or the legacy
`lts/*` default with a recoverable installed LTS. An unselected runtime
stays unselected. Only nvm-managed npm is upgraded.

The version check uses a disposable nvm directory because looking up the
latest LTS rewrites nvm's local aliases. During an approved update, Dotfiles
pins a working legacy default before the download. If `lts/*` already points
to a missing release, it asks nvm for the latest installed LTS. Fresh installs
and updates verify Node, npm and npx before pinning the exact version as
the default. The next update still checks for a newer LTS. A failed upgrade
is reported and the previous installed version is reactivated when available.

If nvm cannot identify an installed LTS, run `nvm install --lts` and retry
the update. Open a fresh terminal after updating to load the pinned version.
The bootstrap installs nvm 0.41.0 when missing. Updating Node leaves nvm itself
unchanged.

Go requires an installed version selected in the user's asdf configuration.
The font update requires an existing Ubuntu Sans Mono installation with a
version stamp. Select the corresponding install component to add one.

Ownership checks prevent Dotfiles from replacing tools it cannot prove it
owns. Graphify updates only when `uv tool list` attributes it to `graphifyy`.
Boost updates only when Dotfiles' ownership marker matches the installed
binary. That marker stays true because Boost's own background self-updater is
off: Agentbot pins both `[update] auto_update` and the `boost-auto-update`
feature flag to false, so nothing replaces the binary behind the marker.
Kubeconform, TFLint, zizmor, Vale, yt-dlp, Trivy and Infracost follow the same marker rule and move to a newer
release only when its digest verifies. The Chrome headless shell follows the
same marker rule and moves to Chrome for Testing's newest Stable build, and
markdownlint-cli2, CSpell, Mermaid CLI and Playwright CLI to the newest npm release.
Codex updates only an active standalone installation. External or
shadowed commands are preserved and reported. Antigravity compares
`agy --version` with the version in its release manifest and updates through
`agy update`; the CLI also updates itself in the background, so the row can
move between runs without Dotfiles doing anything.

## User-local GitHub CLI

Setup selects **GitHub CLI (gh)** by default. The `github_cli` component
installs the latest verified release in `~/.local/bin/gh` and creates a
private receipt at `~/.local/share/vendor-upgrades/gh.json`. APT manages
`/usr/bin/gh` separately. Open a fresh terminal after setup and check
`command -v gh` to confirm the user-local copy takes precedence.

On a machine with only the APT copy, select GitHub CLI in
`dotfiles menu --install`. Normal setup skips an existing verified local
installation. Forced setup (`x`) reinstalls it, including the current
version. Both preserve unrecognized binaries, redirected paths and
orphaned receipts. The executable and receipt must belong to you and
agree on the binary SHA-256 and version. The receipt must identify `gh`,
the official `cli/cli` release tag URL and the original manual upstream
owner or Dotfiles.

`dotfiles fu` maintains an existing local installation. It leaves APT-only
machines on APT until you select the component in setup.

Preview the update before applying it if you want to inspect the target.

```bash
dotfiles update --dry-run
dotfiles fu
gh --version
```

The first install or adoption downloads the stable Linux amd64 or arm64 archive,
even if the manual copy already reports the same version. It checks the
release asset digest from GitHub and runs the staged executable with
`--version`. The digest comes from the same provider as the archive.
Dotfiles refuses downgrades. A successful activation changes the receipt
owner to `dotfiles`. Subsequent `dotfiles update` and `dotfiles fu` runs
check it automatically. Set `DOTFILES_MANAGE_GH=0` to skip local installation and updates for
a run, or export the setting in your local shell configuration to keep it off.

Each replacement saves `gh` and `gh.json` in the private
`~/.local/share/vendor-upgrades/gh-backup.*` directory printed during apply.
A receipt publication failure triggers rollback. For a manual rollback,
stop concurrent updates and restore both files from the same backup to
`~/.local/bin/gh` and `~/.local/share/vendor-upgrades/gh.json`, preserving
permissions. Run `gh --version` and inspect the next preview. Restoring a
manual receipt makes the copy eligible for automatic adoption again. Set
`DOTFILES_MANAGE_GH=0` before updating if you want to keep the restored version.

## Version managers

Updating a runtime and updating the manager that installs it are separate.
Dotfiles updates Node, npm, Go and Graphify, but it never updates nvm, asdf
or uv themselves after installing them. There is no automatic manager update:
one would need ownership checks, a preview, version verification and
rollback first.

| Manager | Dotfiles installs it | Dotfiles updates it | Manual update | Rollback |
|---|---|---|---|---|
| nvm | When missing, from the reviewed 0.41.0 installer | No; it updates Node through nvm | In a clean `~/.nvm` checkout, fetch tags and check out the reviewed tag; never force over local changes | Check out the previous tag; Node directories stay |
| asdf | When missing, or replacing the old Bash version, from the latest release after its SHA-256 digest verifies | No; it updates Go through asdf | Replace `~/.asdf/bin/asdf` with the release binary after its digest verifies | Keep the previous binary beside it until the new one reports its version |
| uv | When missing, through the Graphify installer | No; it updates Graphify through uv | `uv self update VERSION`, only for a standalone install | Keep the previous `uv` and `uvx` executables |

Compare manager versions with their official release pages. Check APT
backlogs against distribution security notices rather than upstream
version numbers. After a manager update, open a new shell and confirm the
manager version, the default Node or Go version, and the managed npm tools.

## Timing

Install, update, and full update each close on a timing block: how long the run
took, and where the time went. The install and the update name their slowest
six; there is no point ranking a list short enough to read whole.

```text
  Update took 1m 31s. Slowest steps:
     1m 09s  apt packages
     0m 06s  npm
```

`TIMING_SUMMARY_LIMIT=0` lists every row instead and drops the word "Slowest",
which is what the full update uses: five sections named "the slowest five" says
nothing about any of them.

## Full update

`dotfiles full-update`, or its short form `dotfiles fu`, performs one
unattended maintenance sequence:

1. Run the repository gate over the shared library and the Dotfiles checkout,
   restarting once if either moves forward. It pulls a clean checkout that is only
   behind, but one with uncommitted changes or commits not on origin stops the
   run, with an error and before Agentbot: replacing local work needs `dotfiles
   update`, where you approve it.
2. Re-apply the components the probes report as already applied, except
   those an update step keeps current (Go, Node, lazygit, lazydocker, the
   agent CLIs, fonts, Graphify, Boost, Kubeconform, TFLint, zizmor, Vale,
   yt-dlp, Trivy, Infracost, the Chrome headless shell, the npm CLIs, Obsidian),
   which step 3 updates.
3. Run the Dotfiles update workflow with approved application prompts.
4. Print the resolved Dotfiles and Agentbot launchers/checkouts, and refuse an
   unexpected Agentbot checkout.
5. Delegate to `agentbot full`, which on an installed machine is Agentbot's
   single update pass.
6. Run Dotfiles and Agentbot Doctor as postflight checks.
7. Report the wall clock of each section.

Agentbot warnings produce a warning outcome; a Doctor error fails postflight.

The sections are the ones the operator watched go past — Dotfiles install,
Dotfiles update, Agentbot (install on a first run, then update), Postflight.
The apt index is refreshed once per run, by whichever phase needs it first. Agentbot's two
halves are one command from here, so it reports them through
`AGENTBOT_TIMING_FILE`: one `<stage> <seconds>` line per stage. An Agentbot that
does not know how to — an older checkout, mid-upgrade — writes nothing and the
whole delegation is recorded as one section.

Each half also reports its own figure on screen, and the run uses that figure
rather than its own clock where one is published. Wrapping the Dotfiles install
from outside starts the clock before the `sudo` prompt, so the section
disagreed with the "Install took" line a few rows above it by however long the
operator spent typing a password. The time at that prompt is shown as its own
section, "Waiting for password", when there was a prompt at all; before, it was
counted in "Dotfiles update", which is what is left of the elapsed time.

`REPO_UPDATE_CALLER_RESTARTS=1` is set for the whole sequence: this run restarts
itself when a checkout moves, so neither repository gate should tell the
operator to run setup again.

The component install in step 1 derives its selection from the probes, never
from a stored answer, so a full update never silently adds a component the
operator did not choose. Components whose installer needs an answer only the
operator can give — Git identity — are excluded.

`dotfiles full-update --force` reinstalls components that are already present,
the unattended equivalent of the execution plan's `x`. From the menu, Full
Update asks with the same keys the plan uses:

| Key | Meaning |
|---|---|
| `c` | Run the full update |
| `x` | Run it, reinstalling components that are already present |
| `q` | Back to the menu |

## Logs

Mutating commands retain timestamped logs under `log/`. Filenames stay
lexicographically newest-first so `dotfiles logs --last` and retention agree.
Each run uses an exclusive file so overlapping commands do not share a capture.

```bash
dotfiles logs
dotfiles logs --last
```

`DOTFILES_LOG_RETAIN` controls retention and defaults to 20.

The menu's Logs screen reports the count and offers the actions a menu can
usefully take on a folder: open it in Explorer or VS Code, or delete the logs.
Deleting keeps back the capture the current run is still writing.

