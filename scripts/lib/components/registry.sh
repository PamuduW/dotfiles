# shellcheck shell=bash
# shellcheck disable=SC2034  # Registry arrays are public to sourced component modules.
# Component registry.
#
# One comp_define call per component. Previously the same 21 components were
# spread across eight arrays, one of which (COMP_LABELS) was positional against
# COMP_KEYS while the rest were keyed: inserting a component and forgetting one
# array silently shifted every label below it, with no test failure because the
# lengths still matched. Declaring each component once makes that impossible.

if [[ -z "${DOTFILES_SHARED_LIB:-}" ]]; then
	# shellcheck source=scripts/lib/shared_resolve.sh
	source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)/shared_resolve.sh"
	dotfiles_shared_require "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)" || return 1
fi
# shellcheck source=/dev/null
source "$DOTFILES_SHARED_LIB/platform.sh"

COMP_KEYS=()
COMP_LABELS=()
COMP_INSTALL_ORDER=()
declare -gA COMP_DESCRIPTIONS=()
declare -gA COMP_PLAN_LABELS=()
declare -gA COMP_PLAN_DETAILS=()
declare -gA COMP_DEPENDS_ON=()
declare -gA COMP_PACKAGE_TAGS=()
declare -gA COMP_ON=()
declare -gA COMP_PLATFORMS=()
# Components this host does not get, each with the reason. Everything else in
# this file, and every caller, sees only the ones it does.
declare -gA COMP_UNAVAILABLE=()
declare -gA _COMP_ORDER_RANK=()

# The names platform_environment prints.
_COMP_KNOWN_PLATFORMS=(wsl linux macos)

# comp_define <key> [--label L] [--plan L] [--detail D] [--desc D]
#             [--depends KEY] [--tags "t1 t2"] [--order N]
#             [--platforms "wsl linux macos"]
#
# --platforms is where the component's installer, probe and update work. Left
# out it means WSL and Linux, so nothing reaches a Mac without being declared.
#
# --order is the install rank (menu display order is declaration order); the
# ranks are sorted into COMP_INSTALL_ORDER by comp_registry_finalize.
comp_define() {
	local key="$1"
	shift
	local label='' plan='' detail='' desc='' depends='' tags='' order=''
	local platforms='wsl linux' platform seen=' '

	while (($#)); do
		case "$1" in
		--label)
			label="$2"
			shift 2
			;;
		--plan)
			plan="$2"
			shift 2
			;;
		--detail)
			detail="$2"
			shift 2
			;;
		--desc)
			desc="$2"
			shift 2
			;;
		--depends)
			depends="$2"
			shift 2
			;;
		--tags)
			tags="$2"
			shift 2
			;;
		--order)
			order="$2"
			shift 2
			;;
		--platforms)
			platforms="$2"
			shift 2
			;;
		*)
			printf 'comp_define %s: unknown option %s\n' "$key" "$1" >&2
			return 2
			;;
		esac
	done

	[[ -n "$key" && -n "$label" && -n "$order" ]] || {
		printf 'comp_define %s: key, --label, and --order are required\n' "$key" >&2
		return 2
	}

	for platform in $platforms; do
		[[ " ${_COMP_KNOWN_PLATFORMS[*]} " == *" $platform "* && "$seen" != *" $platform "* ]] || {
			printf 'comp_define %s: unknown or repeated platform %s\n' "$key" "$platform" >&2
			return 2
		}
		seen+="$platform "
	done
	[[ "$seen" != ' ' ]] || {
		printf 'comp_define %s: --platforms names no platform\n' "$key" >&2
		return 2
	}

	COMP_KEYS+=("$key")
	COMP_LABELS+=("$label")
	COMP_PLATFORMS["$key"]="$platforms"
	COMP_PLAN_LABELS["$key"]="${plan:-$label}"
	COMP_DESCRIPTIONS["$key"]="$desc"
	[[ -n "$detail" ]] && COMP_PLAN_DETAILS["$key"]="$detail"
	[[ -n "$depends" ]] && COMP_DEPENDS_ON["$key"]="$depends"
	[[ -n "$tags" ]] && COMP_PACKAGE_TAGS["$key"]="$tags"
	_COMP_ORDER_RANK["$key"]="$order"
	return 0
}

# Build COMP_INSTALL_ORDER from the declared ranks.
comp_registry_finalize() {
	local key
	COMP_INSTALL_ORDER=()
	while IFS=$'\t' read -r _ key; do
		COMP_INSTALL_ORDER+=("$key")
	done < <(
		for key in "${!_COMP_ORDER_RANK[@]}"; do
			printf '%s\t%s\n' "${_COMP_ORDER_RANK[$key]}" "$key"
		done | sort -n -k1,1
	)
}

# Reduce the registry to what <platform> gets.
#
# The one availability decision. Menu, plan, probes, install, update and full
# update all walk these arrays, so a component removed here is never offered,
# probed or installed, and none of them has to ask which system it is on.
comp_registry_select_platform() {
	local platform="$1" key dependency changed=1 i
	local -a keys=() labels=() order=()
	COMP_UNAVAILABLE=()

	for key in "${COMP_KEYS[@]}"; do
		[[ -n "$platform" && " ${COMP_PLATFORMS[$key]} " == *" $platform "* ]] ||
			COMP_UNAVAILABLE["$key"]="not available on $(_comp_platform_name "$platform")"
	done
	# Whatever needs an unavailable component is unavailable too.
	while ((changed)); do
		changed=0
		for key in "${COMP_KEYS[@]}"; do
			dependency="${COMP_DEPENDS_ON[$key]:-}"
			[[ -n "$dependency" && -z "${COMP_UNAVAILABLE[$key]+x}" ]] || continue
			[[ -n "${COMP_UNAVAILABLE[$dependency]+x}" ]] || continue
			COMP_UNAVAILABLE["$key"]="unavailable: it needs $dependency, which is not available on $(_comp_platform_name "$platform")"
			changed=1
		done
	done

	for i in "${!COMP_KEYS[@]}"; do
		key="${COMP_KEYS[$i]}"
		if [[ -n "${COMP_UNAVAILABLE[$key]+x}" ]]; then
			unset "COMP_DEPENDS_ON[$key]"
			continue
		fi
		keys+=("$key")
		labels+=("${COMP_LABELS[$i]}")
	done
	for key in "${COMP_INSTALL_ORDER[@]}"; do
		[[ -n "${COMP_UNAVAILABLE[$key]+x}" ]] || order+=("$key")
	done
	COMP_KEYS=(${keys[@]+"${keys[@]}"})
	COMP_LABELS=(${labels[@]+"${labels[@]}"})
	COMP_INSTALL_ORDER=(${order[@]+"${order[@]}"})
}

_comp_platform_name() {
	case "$1" in
	wsl) printf 'WSL\n' ;;
	linux) printf 'Linux outside WSL\n' ;;
	macos) printf 'macOS\n' ;;
	*) printf 'this system\n' ;;
	esac
}

comp_is_available() { [[ -z "${COMP_UNAVAILABLE[$1]+x}" ]]; }

comp_define git_identity \
	--label 'Git identity (global user.name / email)' \
	--plan 'Git identity' \
	--platforms 'wsl linux macos' \
	--order 0 \
	--desc $'Set global git user.name and user.email.\nSkip this if you use includeIf for per-directory identities.'

comp_define system_packages \
	--label 'System packages' \
	--plan 'System packages' \
	--platforms 'wsl linux macos' \
	--tags 'core cli system' \
	--order 1 \
	--desc $'Installs the curated package catalog from packages/: APT, or Homebrew on a Mac.\nPackage lib shows every package name, tag, and description.'

comp_define python \
	--label 'Python packages (runtime + common libraries)' \
	--plan 'Python packages' \
	--platforms 'wsl linux macos' \
	--detail '13 apt packages' \
	--tags 'python' \
	--order 2 \
	--desc $'Installs the Python runtime and common scripting libraries globally via apt.\nOn a Mac: pipx from Homebrew, and the libraries for your user only.\nIncludes pip, venv, pipx, HTTP, YAML, HTML, JSON Schema, and document tooling.'

comp_define graphify_cli \
	--label 'Graphify CLI' \
	--plan 'Graphify CLI' \
	--platforms 'wsl linux macos' \
	--detail 'uv tool install graphifyy (optional)' \
	--depends 'python' \
	--order 3 \
	--desc $'Installs the official graphifyy package with uv, exposing the graphify CLI.\nOptional Agent Skills integration for Codex, Cursor, Claude, and compatible assistants.'

comp_define boost_cli \
	--label 'Boost CLI (preview)' \
	--plan 'Boost CLI' \
	--platforms 'wsl linux macos' \
	--detail 'latest verified release' \
	--order 4 \
	--desc $'Installs the latest JFrog Boost CLI release to ~/.local/bin, after verifying\nits published SHA-256 digest. Preview software; enabled by default.\nAgentbot owns Claude, Codex, and Cursor integration.'

comp_define powershell \
	--label 'PowerShell (pwsh)' \
	--plan 'PowerShell' \
	--platforms 'wsl linux macos' \
	--detail 'Microsoft repo + powershell' \
	--tags 'powershell' \
	--order 4 \
	--desc $'Installs Microsoft PowerShell from packages.microsoft.com.\nAdds the Microsoft apt repository if missing, then installs powershell.\nOn a Mac: from Homebrew.'

comp_define go \
	--label 'Go (asdf)' \
	--plan 'Go' \
	--platforms 'wsl linux macos' \
	--detail 'asdf golang latest' \
	--order 5 \
	--desc $'Installs latest Go via asdf and sets it for the user.\nThe selected Go version is available to shells and Go-based tools.'

comp_define nodejs \
	--label 'Node.js LTS (nvm)' \
	--plan 'Node.js' \
	--platforms 'wsl linux macos' \
	--detail 'latest LTS via nvm' \
	--order 12 \
	--desc $'Installs the latest Node.js LTS via nvm (Node Version Manager).\nAlso provides npm for Node-based tools and development workflows.'

comp_define direnv \
	--label 'direnv (env loader + shell hook)' \
	--plan 'direnv' \
	--platforms 'wsl linux macos' \
	--detail 'install/update + bash hook' \
	--order 13 \
	--desc $'Installs or updates direnv to ~/.local/bin via the official installer.\nThe stowed .bashrc provides the direnv Bash hook.'

comp_define docker \
	--label 'Docker Engine' \
	--plan 'Docker' \
	--platforms 'wsl linux macos' \
	--detail 'Docker Engine CE + docker group' \
	--tags 'docker' \
	--order 9 \
	--desc $'Installs Docker Engine CE and safely merges logging defaults into daemon.json.\nAdds your user to the docker group for non-root access.\nOn a Mac: keeps the Docker you have, or adds Colima and the Docker command.'

comp_define portainer \
	--label 'Portainer CE' \
	--plan 'Portainer' \
	--platforms 'wsl linux macos' \
	--detail 'Portainer CE (stopped by default)' \
	--depends 'docker' \
	--order 10 \
	--desc $'Deploys the Portainer CE container (web UI for Docker).\nThe container is stopped by default; start it with dpot.'

comp_define github_cli \
	--label 'GitHub CLI (gh)' \
	--plan 'GitHub CLI' \
	--detail 'latest verified release in ~/.local/bin' \
	--depends 'system_packages' \
	--order 6 \
	--desc $'Installs the verified Linux release of gh in ~/.local/bin.\nKeeps the APT copy and backs up verified local installs before replacement.'

comp_define lazygit \
	--label 'lazygit (git TUI)' \
	--plan 'lazygit' \
	--platforms 'wsl linux macos' \
	--detail 'latest from GitHub' \
	--order 6 \
	--desc $'Terminal UI for Git, downloaded from GitHub releases.\nUse it to review status, stage changes, and manage commits interactively.'

comp_define kubeconform \
	--label 'Kubeconform (Kubernetes schema check)' \
	--plan 'Kubeconform' \
	--platforms 'wsl linux macos' \
	--detail 'latest verified release' \
	--order 6 \
	--desc $'Installs the latest Kubeconform release to ~/.local/bin after verifying the\nSHA-256 digest GitHub publishes. Checks manifests against Kubernetes schemas;\nit does not replace kubectl --dry-run=server.'

comp_define tflint \
	--label 'TFLint (Terraform linter)' \
	--plan 'TFLint' \
	--platforms 'wsl linux macos' \
	--detail 'latest verified release' \
	--order 6 \
	--desc $'Installs the latest TFLint release to ~/.local/bin after verifying the SHA-256\ndigest GitHub publishes. Provider rule plugins and .tflint.hcl belong to each\nrepository; Dotfiles installs neither.'

comp_define zizmor \
	--label 'zizmor (GitHub Actions security)' \
	--plan 'zizmor' \
	--platforms 'wsl linux macos' \
	--detail 'latest verified release' \
	--order 6 \
	--desc $'Installs the latest zizmor release to ~/.local/bin after verifying the SHA-256\ndigest GitHub publishes. Runs offline; no GitHub token is configured.'

comp_define chrome_headless \
	--label 'Chrome headless shell (Archify browser gate)' \
	--plan 'Chrome headless shell' \
	--platforms 'wsl linux macos' \
	--detail 'latest Chrome for Testing Stable' \
	--order 6 \
	--desc $'Installs the latest Chrome for Testing headless shell to\n~/.local/share/chrome-headless-shell, linked from ~/.local/bin. The Archify\nskill drives it for its browser gate. Google publishes no checksum for it.'

comp_define vale \
	--label 'Vale (prose linter)' \
	--plan 'Vale' \
	--platforms 'wsl linux macos' \
	--detail 'latest verified release' \
	--order 6 \
	--desc $'Installs the latest Vale release to ~/.local/bin after verifying the SHA-256\ndigest GitHub publishes. Styles and .vale.ini belong to each repository.'

comp_define yt_dlp \
	--label 'yt-dlp (captions and metadata)' \
	--plan 'yt-dlp' \
	--platforms 'wsl linux macos' \
	--detail 'latest verified release' \
	--order 6 \
	--desc $'Installs the latest yt-dlp release binary to ~/.local/bin after verifying the\nSHA-256 digest GitHub publishes. For captions and metadata, not media downloads.'

comp_define trivy \
	--label 'Trivy (security scanner)' \
	--plan 'Trivy' \
	--platforms 'wsl linux macos' \
	--detail 'latest verified release' \
	--order 6 \
	--desc $'Installs the latest Trivy release to ~/.local/bin after verifying the SHA-256\ndigest GitHub publishes. Telemetry and the version check are off; its\nvulnerability database cache is about 1.6 GB in ~/.cache/trivy.'

comp_define infracost \
	--label 'Infracost (Terraform cost estimates)' \
	--plan 'Infracost' \
	--platforms 'wsl linux macos' \
	--detail 'latest verified release' \
	--order 6 \
	--desc $'Installs the latest Infracost release to ~/.local/bin after verifying the\nSHA-256 digest GitHub publishes. Log in once per machine with\n`infracost auth login`; plugin auto-update is off and `infracost setup` is\nnever run.'

comp_define terraform_mcp \
	--label 'Terraform MCP server (registry docs for agents)' \
	--plan 'Terraform MCP server' \
	--platforms 'wsl linux macos' \
	--detail 'signed HashiCorp release' \
	--order 6 \
	--desc $'Installs HashiCorp\'s terraform-mcp-server to ~/.local/bin after verifying\nits SHA256SUMS signature against HashiCorp\'s release key, by fingerprint. Agentbot\nregisters it with only the public registry toolset; no Terraform Cloud token.'

comp_define markdownlint_cli2 \
	--label 'markdownlint-cli2 (Markdown linter)' \
	--plan 'markdownlint-cli2' \
	--platforms 'wsl linux macos' \
	--detail 'latest npm release, own prefix' \
	--depends 'nodejs' \
	--order 13 \
	--desc $'Installs the latest markdownlint-cli2 into ~/.local/share/dotfiles-npm,\nlinked from ~/.local/bin. Rules belong to each repository.'

comp_define cspell \
	--label 'CSpell (spell checker)' \
	--plan 'CSpell' \
	--platforms 'wsl linux macos' \
	--detail 'latest npm release, own prefix' \
	--depends 'nodejs' \
	--order 13 \
	--desc $'Installs the latest CSpell into ~/.local/share/dotfiles-npm, linked from\n~/.local/bin. Dictionaries and configuration belong to each repository.'

comp_define mermaid_cli \
	--label 'Mermaid CLI (mmdc)' \
	--plan 'Mermaid CLI' \
	--platforms 'wsl linux macos' \
	--detail 'latest npm release, own prefix' \
	--depends 'nodejs' \
	--order 13 \
	--desc $'Installs the latest Mermaid CLI into ~/.local/share/dotfiles-npm, linked from\n~/.local/bin. Renders through the Chrome headless shell component; no second\nChrome is downloaded. About 460 MB of npm dependencies.'

comp_define playwright_cli \
	--label 'Playwright CLI (browser automation for agents)' \
	--plan 'Playwright CLI' \
	--platforms 'wsl linux macos' \
	--detail 'latest npm release, own prefix' \
	--depends 'nodejs' \
	--order 13 \
	--desc $'Installs the latest @playwright/cli into ~/.local/share/dotfiles-npm for\nagent browser automation on the Chrome headless shell. See docs/components.md.'

comp_define lazydocker \
	--label 'lazydocker (docker TUI)' \
	--plan 'lazydocker' \
	--platforms 'wsl linux macos' \
	--detail 'latest from GitHub' \
	--depends 'docker' \
	--order 11 \
	--desc $'Terminal UI for Docker, downloaded from GitHub releases.\nUse it to inspect containers, images, logs, and Compose services.'

comp_define cursor_cli \
	--label 'Cursor CLI' \
	--plan 'Cursor CLI' \
	--platforms 'wsl linux macos' \
	--detail 'cursor.com installer' \
	--order 14 \
	--desc $'Installs the Cursor editor CLI from cursor.com.\nUpdate it later through the Dotfiles update workflow.'

comp_define codex_cli \
	--label 'Codex CLI' \
	--plan 'Codex CLI' \
	--platforms 'wsl linux macos' \
	--detail 'chatgpt.com standalone installer' \
	--order 15 \
	--desc $'Installs OpenAI Codex CLI with the official standalone installer.\nUpdates it later through the Dotfiles update workflow.'

comp_define claude_cli \
	--label 'Claude CLI' \
	--plan 'Claude CLI' \
	--platforms 'wsl linux macos' \
	--detail 'claude.ai installer' \
	--order 16 \
	--desc $'Installs Anthropic Claude CLI from claude.ai.\nUpdate it later through the Dotfiles update workflow.'

comp_define antigravity_cli \
	--label 'Antigravity CLI' \
	--plan 'Antigravity CLI' \
	--platforms 'wsl linux macos' \
	--detail 'antigravity.google release, SHA-512 verified' \
	--order 16 \
	--desc $'Installs Google Antigravity CLI (agy) to ~/.local/bin after verifying the\nSHA-512 digest in its release manifest. Shell profiles are left untouched.'

comp_define ubuntu_sans_mono_fonts \
	--label 'Ubuntu Sans Mono fonts' \
	--plan 'Ubuntu Sans Mono fonts' \
	--platforms 'wsl linux macos' \
	--detail 'Ubuntu Sans Mono -> WSL + Windows user fonts' \
	--order 17 \
	--desc $'Downloads the latest official Ubuntu Sans Mono static fonts to ~/.local/share/fonts/.\nAlso installs for the current Windows user when WSL interop is available.\nOn a Mac: to ~/Library/Fonts.'

comp_define obsidian \
	--label 'Obsidian (desktop app)' \
	--plan 'Obsidian' \
	--platforms 'wsl linux macos' \
	--detail 'official .deb, SHA-256 verified' \
	--order 18 \
	--desc $'Installs the Obsidian desktop app from its official amd64 .deb after verifying\nthe SHA-256 digest GitHub publishes. It opens on the Windows desktop through\nWSLg; skipped when the session has no GUI display.\nOn a Mac: the app from Homebrew, which then updates itself.'

comp_define dotfiles \
	--label 'Apply dotfiles (stow)' \
	--plan 'Dotfiles' \
	--platforms 'wsl linux macos' \
	--detail 'stow bash, bin, readline' \
	--depends 'system_packages' \
	--order 19 \
	--desc $'Uses GNU Stow to link bash, bin, and readline configuration into $HOME.\nBacks up an existing .bashrc, .bash_aliases, and .inputrc first.\nYour login shell stays as it is; on a Mac these files apply inside Homebrew Bash.'

comp_define wsl_conf \
	--label 'WSL config (systemd, appendWindowsPath)' \
	--plan 'WSL config' \
	--platforms 'wsl' \
	--detail 'systemd=true, appendWindowsPath=true' \
	--order 7 \
	--desc $'Sets systemd=true and appendWindowsPath=true in /etc/wsl.conf.\nRequires wsl --shutdown from Windows to take effect.'

comp_define git_credential \
	--label 'Git config (credentials + submodules)' \
	--plan 'Git config' \
	--platforms 'wsl linux macos' \
	--detail 'credential helper + recursive submodule defaults' \
	--order 8 \
	--desc $'Sets credential.helper to Windows GCM for HTTPS when available. Any other\nhelper is kept, including the macOS Keychain one Homebrew Git comes with.\nSets submodule.recurse, fetch.recurseSubmodules, push.recurseSubmodules=check, and status.submoduleSummary.'

comp_registry_finalize
# An unknown system gets nothing rather than a guess.
COMP_PLATFORM="$(platform_environment 2>/dev/null || true)"
# The shared Python probes read it too.
export COMP_PLATFORM
comp_registry_select_platform "$COMP_PLATFORM"

# Homebrew installs the system packages here, instead of APT.
comp_uses_homebrew() { [[ "$COMP_PLATFORM" == macos ]]; }

# Selection predicate. Lives beside COMP_ON so the component modules that use it
# (probes, install_dispatch, menus) do not depend on scripts/install.sh.
is_on() { [[ "${COMP_ON[$1]:-0}" -eq 1 ]]; }

comp_dependency() {
	printf '%s\n' "${COMP_DEPENDS_ON[$1]:-}"
}

comp_package_tags() {
	printf '%s\n' "${COMP_PACKAGE_TAGS[$1]:-}"
}

comp_index_of() {
	local wanted="$1" i
	for i in "${!COMP_KEYS[@]}"; do
		[[ "${COMP_KEYS[$i]}" == "$wanted" ]] && {
			printf '%s\n' "$i"
			return 0
		}
	done
	return 1
}

comp_registry_validate() {
	local key dependency previous_index current_index
	local -A known=() ordered=()
	for key in "${COMP_KEYS[@]}"; do
		[[ -z "${known[$key]+x}" ]] || {
			printf 'duplicate component key: %s\n' "$key" >&2
			return 1
		}
		known[$key]=1
	done
	# comp_define appends to both, so this can only trip if something wrote to
	# the arrays directly.
	[[ "${#COMP_KEYS[@]}" -eq "${#COMP_LABELS[@]}" ]] || {
		printf 'component key/label count mismatch\n' >&2
		return 1
	}
	# Every component needs a status probe and an install action, or it will
	# silently report "probe failed" / do nothing when selected.
	for key in "${COMP_KEYS[@]}"; do
		if declare -F "_comp_probe_${key}" >/dev/null 2>&1; then
			:
		else
			printf 'component without a probe: %s\n' "$key" >&2
			return 1
		fi
	done
	# The same promise the probe check makes: a component that cannot be
	# installed would be selectable, run, and fail with a bare non-zero from
	# comp_call_fn and nothing to say why.
	for key in "${COMP_KEYS[@]}"; do
		declare -F "_comp_install_${key}" >/dev/null 2>&1 || {
			printf 'component without an installer: %s\n' "$key" >&2
			return 1
		}
	done
	for key in "${!COMP_DEPENDS_ON[@]}"; do
		dependency="${COMP_DEPENDS_ON[$key]}"
		[[ -n "${known[$key]+x}" && -n "${known[$dependency]+x}" ]] || {
			printf 'invalid dependency: %s -> %s\n' "$key" "$dependency" >&2
			return 1
		}
	done
	for key in "${COMP_INSTALL_ORDER[@]}"; do
		[[ -n "${known[$key]+x}" && -z "${ordered[$key]+x}" ]] || {
			printf 'invalid or duplicate install-order key: %s\n' "$key" >&2
			return 1
		}
		ordered[$key]="${#ordered[@]}"
	done
	[[ "${#ordered[@]}" -eq "${#known[@]}" ]] || {
		printf 'install order does not contain every component\n' >&2
		return 1
	}
	for key in "${!COMP_DEPENDS_ON[@]}"; do
		dependency="${COMP_DEPENDS_ON[$key]}"
		current_index="${ordered[$key]}"
		previous_index="${ordered[$dependency]}"
		((previous_index < current_index)) || {
			printf 'dependency must be installed first: %s -> %s\n' "$key" "$dependency" >&2
			return 1
		}
	done
}

comp_registry_validate_contract() {
	local key operation function_name
	comp_registry_validate || return 1
	for key in "${COMP_KEYS[@]}"; do
		[[ -n "${COMP_DESCRIPTIONS[$key]:-}" && -n "${COMP_PLAN_LABELS[$key]:-}" ]] || {
			printf 'component metadata missing: %s\n' "$key" >&2
			return 1
		}
		for operation in probe install; do
			function_name="_comp_${operation}_${key}"
			declare -F "$function_name" >/dev/null 2>&1 || {
				printf 'component contract missing: %s\n' "$function_name" >&2
				return 1
			}
		done
	done
}

comp_registry_init() {
	local _key
	for _key in "${COMP_KEYS[@]}"; do
		COMP_ON["$_key"]=1
	done

	# Git identity requires the operator's name and email.
	COMP_ON[git_identity]=0
}

# Requested by name on a host that does not get them. run_install counts each as
# a component that needs attention, so a run cannot succeed by skipping it.
COMP_REFUSED_REQUESTS=()

# Non-interactive: honor DOTFILES_COMPONENTS (comma-separated COMP_KEYS);
# otherwise use the same safe defaults as the interactive menu.
apply_dotfiles_components_env() {
	local _key part

	comp_registry_init
	COMP_REFUSED_REQUESTS=()

	[[ -n "${DOTFILES_COMPONENTS:-}" ]] || return 0

	for _key in "${COMP_KEYS[@]}"; do
		COMP_ON["$_key"]=0
	done

	IFS=',' read -r -a _parts <<<"$DOTFILES_COMPONENTS"
	for part in "${_parts[@]}"; do
		part="${part// /}"
		[[ -n "$part" ]] || continue
		if [[ -n "${COMP_ON[$part]+x}" ]]; then
			COMP_ON["$part"]=1
		elif ! comp_is_available "$part"; then
			COMP_REFUSED_REQUESTS+=("$part")
			printf 'warn: %s was requested but is %s\n' "$part" "${COMP_UNAVAILABLE[$part]}" >&2
		else
			printf 'warn: unknown DOTFILES_COMPONENTS key: %s\n' "$part" >&2
		fi
	done

	comp_enable_dependencies
}

# Turn a selection into one that can actually install.
#
# The menu has always done this -- toggling Portainer on enables Docker, and
# toggling Docker off takes Portainer with it -- but the environment variable
# set COMP_ON directly and skipped it. `DOTFILES_COMPONENTS=dotfiles` therefore
# asked to stow without `system_packages`, which is where `stow` comes from, and
# the component failed for a reason nothing on screen explained.
#
# Enabling rather than refusing, because that is what the menu does with the
# same input, and it is said out loud so the run is not quietly wider than what
# was asked for. Loops until stable: a dependency may have one of its own.
comp_enable_dependencies() {
	local key dependency changed=1

	while ((changed)); do
		changed=0
		for key in "${COMP_KEYS[@]}"; do
			[[ "${COMP_ON[$key]:-0}" -eq 1 ]] || continue
			dependency="${COMP_DEPENDS_ON[$key]:-}"
			[[ -n "$dependency" ]] || continue
			[[ "${COMP_ON[$dependency]:-0}" -eq 0 ]] || continue
			COMP_ON["$dependency"]=1
			changed=1
			printf 'note: %s needs %s, which has been enabled too\n' "$key" "$dependency" >&2
		done
	done
}

comp_call_fn() {
	local prefix="$1"
	local key="$2"
	local fn="${prefix}${key}"

	if declare -f "$fn" >/dev/null 2>&1; then
		"$fn"
	else
		return 1
	fi
}

comp_description() {
	local description="${COMP_DESCRIPTIONS[$1]:-}"
	[[ -n "$description" ]] || return 1
	printf '%s\n' "$description"
}

comp_plan_row() {
	local key="$1" label="${COMP_PLAN_LABELS[$1]:-}" detail
	[[ -n "$label" ]] || return 1
	if ! is_on "$key"; then
		if [[ "$key" == git_identity ]] && git config --global --list 2>/dev/null | grep -q '^includeif\.'; then
			ui_print_plan_row "$label" 'skip (conditional includes detected)' 0
		else
			ui_print_plan_row "$label" 'skip' 0
		fi
		return
	fi
	case "$key" in
	git_identity) detail="$SETUP_GIT_NAME <$SETUP_GIT_EMAIL>" ;;
	system_packages)
		local tags count
		tags="$(comp_package_tags "$key")"
		# shellcheck disable=SC2086 # Component package tags are an internal word list.
		count="$(read_packages_by_tags $tags | wc -l)"
		detail="${count} packages (@${tags// / @})"
		;;
	python)
		detail="${COMP_PLAN_DETAILS[$key]:-}"
		if comp_uses_homebrew; then detail="pipx + ${#PYTHON_LIBS[@]} libraries for this user"; fi
		;;
	*)
		detail="${COMP_PLAN_DETAILS[$key]:-}"
		if comp_uses_homebrew; then
			case "$key" in
			docker) detail='the Docker you have, or Colima + Docker CLI' ;;
			powershell) detail='from Homebrew' ;;
			ubuntu_sans_mono_fonts) detail='Ubuntu Sans Mono -> ~/Library/Fonts' ;;
			obsidian) detail='app from Homebrew, updates itself' ;;
			esac
		fi
		;;
	esac
	ui_print_plan_row "$label" "$detail" 1
}

comp_probe() {
	if comp_call_fn '_comp_probe_' "$1"; then
		return 0
	fi
	printf '—|unknown component\n'
}

comp_install() {
	comp_call_fn '_comp_install_' "$1"
}
