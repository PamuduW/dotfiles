# Development and validation

## Work in the source checkout

Make changes in the development repository, not the installed `$HOME/dotfiles`
checkout. Read `AGENTS.md`, inspect Git status, and preserve unrelated staged,
modified, and untracked files.

## Complete gate

Run:

```bash
./scripts/validate.sh
```

The gate checks Bash syntax, production ShellCheck, test-harness warnings,
shfmt, JSON syntax, `zizmor` over the workflows, shared-library drift, diff
whitespace, and every discovered shell test. Validation requires stable shfmt
3.15.0 or newer. CI downloads the latest stable Linux release from
`mvdan/sh` and checks the binary against the SHA-256 digest published for that
asset in GitHub Releases. To use the same formatter in a temporary directory:

```bash
tools_dir="$(mktemp -d)"
bash .github/scripts/fetch-shfmt.sh "$tools_dir"
PATH="$tools_dir:$PATH" ./scripts/validate.sh
```

CI uses its read-only workflow token for release metadata to avoid the shared
unauthenticated API rate limit. Local invocations can supply `GITHUB_TOKEN` in
the environment as well. The binary download is unauthenticated and still
requires a matching SHA-256 digest.

Other missing optional tools are skipped with a note. CI runs the gate on every push to `main` and
`development`, and daily with the fresh-machine bootstrap job.

The fresh-machine job uses the `ubuntu-24.04` runner to match the WSL acceptance
target. The normal gate still uses `ubuntu-latest`. See GitHub's
[supported runner labels](https://docs.github.com/en/actions/reference/runners/github-hosted-runners).
It runs the published Dotfiles bootstrap from `/tmp` as a new user and
selects the Git configuration component without a terminal. It
allows 45 minutes for install and update, including the runner's system package
upgrades. The bootstrap download retries transient HTTP failures. Both phases
must finish successfully.
The job verifies the resulting Git setting, both checkouts and the Dotfiles CLI.

To apply repository formatting and then run the gate:

```bash
./scripts/validate.sh --format
```

Formatting is mechanical; always inspect the resulting diff.

## Focused tests

Each `tests/test_*.sh` file is independently runnable. Examples:

```bash
bash tests/test_installers.sh
bash tests/test_git_wrapper.sh
bash tests/test_full_update.sh
```

`tests/run.sh` discovers the full test set. Test harnesses isolate HOME, XDG
state, logs, external commands, and network boundaries. Unconfigured network
fakes fail closed.

## Shared libraries

Shared report, Git-repository, token, and TUI code lives in the
[dotfiles-shared](https://github.com/PamuduW/dotfiles-shared) repository, which
this installer and Agentbot both resolve at runtime. There is no vendored copy
here and no sync step: edit it there, then run both suites, which exercise it
through their parity tests.

The checkout is found via `DOTFILES_SHARED_DIR`, then a sibling of this
repository, then `$HOME/dotfiles-shared`. Raise its `CONTRACT` only for a
change that is not backward compatible, and update both consumers together.

## Documentation changes

Verify commands and component claims against `scripts/lib/command_metadata.sh`,
`scripts/lib/components/registry.sh`, installers, probes, update modules, and
tests. The README is an entry point; detailed behavior belongs in `docs/`.

Before handoff, run `git diff --check`, inspect `git diff`, and report the full
gate result plus any environmental or pre-existing failure.

