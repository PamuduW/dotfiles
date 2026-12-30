# packages

This folder holds the package list for the WSL/Debian/Ubuntu bootstrap.

## Files

- `packages.txt`  
  The authoritative list of packages to install via `apt-get`.

- `packages-macos.txt`
  The Homebrew counterpart, in the same format, used on a Mac.

## On a Mac

Missing packages are installed by name. Ones already there are kept as they are
until `dotfiles update`. If one fails, the others are still installed and the
failures are named. The list leaves out:

- what macOS or its command line tools already provide: compilers, `curl`,
  `sqlite3`, `lsof`, `dig`, `nc`, `zip` and `unzip`
- what exists only for Linux or WSL: `bubblewrap`, `lshw`, `strace`, `wslu`,
  `xdg-utils`
- `xlsx2csv`, which Homebrew does not have
- LibreOffice and Inkscape, which are Mac applications rather than formulae
- the Python libraries in the `@python` group. Homebrew does not have most of
  them, so `scripts/lib/python_libs.sh` installs them with pip into your own
  library folder (`~/Library/Python`), where `python3` finds them. Homebrew's
  and Apple's Python folders are not written to. After Homebrew moves to a new
  Python version, run the Python component again.

## Installer behavior

`packages.txt` uses `# @tag` section headers (e.g. `@core`, `@cli`, `@python`, `@system`).
Each package entry uses `package-name  # concise description`. The installer
strips the inline comment before invoking apt, while the read-only Package lib
uses it as display metadata. Package names remain the authoritative install set.

When you run `./install.sh` (root shim to `scripts/install.sh`), the interactive
installer exposes package-backed components. **System packages** owns the
`@core`, `@cli`, and `@system` groups; **Python packages** owns `@python` and
installs its runtime and libraries globally through apt rather than system-wide
pip. Python command-line applications can use the isolated `pipx` workflow.
Installation and status probes read that same ownership metadata. The installer also:

- Adds small compatibility fixes for Debian/Ubuntu quirks:
  - `fd-find` installs the `fdfind` binary (because `fd` is already taken)
  - The installer creates: `~/bin/fd -> /usr/bin/fdfind` if missing

Upstream note on `fd` naming: the `fd` project recommends adding a link to `fd` after installing `fd-find` on Debian-based systems.

## Notes on a few tools

- `duf`: friendly disk-usage viewer (like `df`, but nicer)
- `ripgrep` (`rg`): fast recursive search
- `mtr-tiny`: terminal MTR (ping + traceroute)
- `fd-find`: fast `find` alternative (binary is `fdfind`, linked to `fd` by installer)
- `fzf`: fuzzy finder (best used inside pipelines)
- `zoxide`: smarter directory jumping tool (needs shell init to enable `z`)
- `eza`: modern replacement for `ls` (icons require Nerd Font on your terminal)
- `glances`: interactive system monitor
- `magic-wormhole`: secure file transfer CLI (`wormhole send ...`)

## Optional tools that may not be available via default apt repos

`lazygit` and `lazydocker` are **not** included in `packages.txt` because they're not available in Ubuntu's default repositories.

The installer automatically downloads and installs them from official GitHub releases:
- **lazygit**: TUI for git operations
- **lazydocker**: TUI for Docker management

If you prefer not to install them, deselect lazygit/lazydocker from the interactive toggle menu when running `./install.sh`.

## Enabling zoxide

The stowed `.bashrc` already initializes zoxide automatically. After running the installer with both "System packages" and "Apply dotfiles" enabled, the `z` command is available in new shells.
