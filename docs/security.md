# Security boundaries

## Downloads

- Vendor shell installers are downloaded over HTTPS to a temporary file and
  syntax-checked before Bash executes them. They remain moving upstream
  channels rather than checksum-pinned artifacts.
- GitHub-release installers for lazygit and lazydocker verify the selected
  archive against the exact release checksum manifest. New binaries install
  under `~/.local/bin` with a receipt containing the version and executable
  SHA-256. Updates require that receipt to match the regular binary at the
  managed path and the active command. External, shadowed, symlinked, tampered
  and unreceipted installations are preserved, including redirected parent
  directories and legacy copies in
  `/usr/local/bin`. They are never adopted automatically: the operator must
  remove or move an external installation deliberately before a fresh managed
  install. A failed download, version check or activation retains the previous
  binary and receipt. Failed release lookups report unknown freshness and fail
  application instead of claiming the installed version is current.
- The PowerShell GitHub `.deb` fallback verifies GitHub's SHA-256 digest for
  the exact selected asset and tag before invoking privileged APT. Missing,
  malformed or mismatching metadata stops installation.
- Boost, Kubeconform, TFLint, zizmor, Vale, yt-dlp, Trivy and Infracost install a release asset
  verified against the SHA-256 digest GitHub publishes for it, and only the
  CLI binary. Trivy also publishes Sigstore signatures; they are not checked
  (the operator's decision, 2026-10-14), so a release built by a compromised
  pipeline would still install.
- Markdownlint's private npm prefix overrides KaTeX to `^0.18.2` and RE2JS to
  `^2.8.7` because its upstream dependencies still select affected versions.
  These floors address [GHSA-238p-pmpm-9mq7](https://github.com/advisories/GHSA-238p-pmpm-9mq7)
  (updated 2026-10-05) and [GHSA-gg6h-894w-4m9c](https://github.com/advisories/GHSA-gg6h-894w-4m9c)
  (updated 2026-10-28). Installation still skips package scripts; review these
  overrides when upstream changes its dependency constraints.
- markdownlint-cli2, CSpell, Mermaid CLI and Playwright CLI install from npm, which checks each
  tarball against the registry's integrity hash. Their dependencies follow the
  package's version ranges rather than a lockfile, and package install scripts
  never run.
- The Chrome headless shell has no published checksum. Its version and URL
  come from Chrome for Testing's version list, the URL must be in Google's
  `chrome-for-testing-public` bucket, every archive member must stay inside
  the build directory, and the unpacked shell must report that version before
  it replaces the installed one. Integrity beyond that rests on HTTPS.
- Ubuntu Sans Mono fonts require the selected release asset's published GitHub SHA-256
  digest before extraction. Missing digests and mismatches stop installation.
  ZIP entries are checked before unpacking; absolute paths, traversal, Windows
  paths, duplicate names, links and special file types are rejected. If both
  activation and restoration fail, the previous fonts remain in the reported
  backup directory for manual recovery. This verifies artifact integrity,
  not the trustworthiness of the publisher's release pipeline.
- Portainer follows the stable LTS tag and preserves custom container layouts.

Before activation, the release CLI, Boost, Antigravity, Chrome, asdf, direnv
and npm installers require their version command to exit successfully and
report the complete expected version. Printing a matching version before failing is
refused. asdf migration extracts and validates beside the installed binary,
then replaces it with a rename; extraction, probe and activation failures
preserve the previous executable and plugins.

Release files and managed npm/Chrome directories retain a private backup through
command-link and version-stamp publication. A publication failure restores the
previous install and metadata; if restoration fails, the backup is retained and
its path is reported for manual recovery. Directory command destinations are
refused, and downloaded font-copy failures stop before activation.

Release-version metadata is cached under a user-owned directory with mode
0700, with the same checks on its per-process subdirectory. Symlinked,
foreign-owned or non-private cache directories are refused; cache failure
falls back to the API. Cache entry symlinks are ignored and writes use an
atomic rename within the private directory.

Remote metadata failures fail closed where ownership or integrity cannot be
proven. Optional GitHub authentication is loaded through a private curl-config
boundary so token values do not appear in process arguments or reports.

## Credentials and secrets

The optional shared GitHub token is stored under
`${XDG_CONFIG_HOME:-$HOME/.config}/agentbot/` with strict permissions. Command
and Package lib never render its value. Invalid or unsafe saved state falls back
to anonymous access with a warning.

Codex pairing values are terminal-only secrets.

## Privilege boundary

Most tool installers run as the user. Apt, PowerShell repository setup, Docker,
Docker-group membership, `/etc/wsl.conf`, and selected system destinations use
`sudo`. Docker commands first try the user's current access and fall back to
`sudo docker` when required, except on a Mac, where Docker belongs to the user
and nothing uses `sudo`. When the run primes a new sudo authentication,
its owning process invalidates that ticket on exit, including failure and
handled HUP, INT and TERM signals. Authentication available before the run is
left alone. Forced termination such as SIGKILL cannot run cleanup.

Docker daemon JSON is merged rather than overwritten. Conflicting logging
settings stop configuration and prevent a restart. Existing Git credential
helpers are preserved. When Windows GCM is found it is added after them, and
replaces only an earlier Windows GCM entry. On a Mac, Homebrew Git asks the
Keychain first and then a helper of your own. An empty `credential.helper` entry
before yours leaves the Keychain out.

## Ownership boundary

Dotfiles updates only binaries whose installation owner it can prove. It does
not configure Graphify or Boost inside coding agents, manage Agentbot policy,
accept Boost agreements, enable BoostGraph, or silently remove external Codex
installations.

The stowed `.bashrc` does export `BOOST_FEATURE_FLAGS_DISABLE=1`, for every
shell, interactive or not. Boost's feature-flag refresh otherwise sends the Git
email and the repository name to JFrog whenever its cache expires, from any
agent hook (measured 2026-10-08). Agentbot pins every flag locally, so the
remote values change nothing.

Repository replacement preserves recoverable Git state before changing a
dirty, ahead, or diverged checkout. It never runs `git clean` and leaves ignored
files alone.

