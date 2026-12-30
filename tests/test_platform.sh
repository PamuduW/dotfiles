#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091,SC2317  # Loader paths and indirect test doubles.
# Platform detection, and the release asset names that depend on it.
#
# Every host here is simulated by replacing uname and sysctl. A Darwin row
# proves the routing only; it is not evidence that anything runs on a Mac.
set -euo pipefail

TEST_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd -- "$TEST_DIR/.." && pwd)"
# shellcheck source=tests/lib/harness.sh
source "$TEST_DIR/lib/harness.sh"
test_harness_init
test_harness_report_init

PLATFORM_LIB="$DOTFILES_SHARED_ROOT/scripts/lib/shared/platform.sh"

# fake_host <kernel> <machine> <release> [translated: 1, 0 or absent]
fake_host() {
	HOST_KERNEL="$1" HOST_MACHINE="$2" HOST_RELEASE="$3" HOST_TRANSLATED="${4:-absent}"
	unset WSL_DISTRO_NAME WSL_INTEROP
	uname() {
		case "$1" in
		-s) printf '%s\n' "$HOST_KERNEL" ;;
		-m) printf '%s\n' "$HOST_MACHINE" ;;
		-r) printf '%s\n' "$HOST_RELEASE" ;;
		*) return 64 ;;
		esac
	}
	sysctl() {
		[[ "$*" == '-n sysctl.proc_translated' && "$HOST_TRANSLATED" != absent ]] || return 1
		printf '%s\n' "$HOST_TRANSLATED"
	}
}

# Columns: host|kernel|machine|release|translated|WSL_DISTRO_NAME|os|arch|environment
# A `-` result means the query must fail, print nothing on stdout and explain
# itself on stderr.
HOSTS=(
	'WSL Ubuntu x86_64|Linux|x86_64|6.18.58.1-microsoft-standard-WSL2|absent|Ubuntu|linux|amd64|wsl'
	'WSL Debian arm64|Linux|aarch64|6.6.87.2-microsoft-standard-WSL2|absent|Debian|linux|arm64|wsl'
	'WSL with the interop variables stripped|Linux|x86_64|6.18.58.1-microsoft-standard-WSL2|absent||linux|amd64|wsl'
	'WSL on a custom kernel|Linux|x86_64|6.18.0-custom|absent|Ubuntu|linux|amd64|wsl'
	'Linux CI runner|Linux|x86_64|6.17.0-1010-azure|absent||linux|amd64|linux'
	'Linux arm64|Linux|aarch64|6.17.0-generic|absent||linux|arm64|linux'
	'Apple Silicon|Darwin|arm64|27.1.0|0||darwin|arm64|macos'
	'Apple Silicon without the sysctl|Darwin|arm64|27.1.0|absent||darwin|arm64|macos'
	'Rosetta shell|Darwin|x86_64|27.1.0|1||darwin|-|macos'
	'Intel Mac|Darwin|x86_64|25.0.0|absent||darwin|amd64|macos'
	'unknown system|FreeBSD|amd64|15.0|absent||-|amd64|-'
	'unknown processor|Linux|riscv64|6.17.0-generic|absent||linux|-|linux'
	'no uname answer||||absent||-|-|-'
)

expect_query() {
	local host="$1" query="$2" expected="$3" actual rc=0
	actual="$("$query" 2>"$TEST_HARNESS_ROOT/stderr")" || rc=$?
	if [[ "$expected" == - ]]; then
		[[ "$rc" -ne 0 && -z "$actual" && -s "$TEST_HARNESS_ROOT/stderr" ]] && return 0
	else
		[[ "$rc" -eq 0 && "$actual" == "$expected" && ! -s "$TEST_HARNESS_ROOT/stderr" ]] && return 0
	fi
	printf '%s: %s gave rc=%s "%s", expected "%s"\n' "$host" "$query" "$rc" "$actual" "$expected" >&2
	return 1
}

test_host_table() (
	source "$PLATFORM_LIB"
	local row host kernel machine release translated distro os arch environment failures=0
	for row in "${HOSTS[@]}"; do
		IFS='|' read -r host kernel machine release translated distro os arch environment <<<"$row"
		fake_host "$kernel" "$machine" "$release" "$translated"
		[[ -z "$distro" ]] || export WSL_DISTRO_NAME="$distro"
		expect_query "$host" platform_os "$os" || failures=$((failures + 1))
		expect_query "$host" platform_arch "$arch" || failures=$((failures + 1))
		expect_query "$host" platform_environment "$environment" || failures=$((failures + 1))
	done
	((failures == 0))
)

test_rosetta_diagnostic_names_the_fix() (
	source "$PLATFORM_LIB"
	fake_host Darwin x86_64 27.1.0 1
	local message
	! message="$(platform_arch 2>&1)" || return 1
	[[ "$message" == *Rosetta* && "$message" == *'arch -arm64'* ]]
)

# sysctl is in /usr/sbin, which a minimal PATH can leave out. Missing it would
# read a Rosetta shell as an Intel Mac and select the wrong binaries.
test_rosetta_is_found_without_sbin_on_path() (
	source "$PLATFORM_LIB"
	local sysctl_path="$TEST_HARNESS_ROOT/sysctl-path"
	fake_host Darwin x86_64 27.1.0 1
	sysctl() {
		printf '%s\n' "$PATH" >"$sysctl_path"
		printf '1\n'
	}
	PATH=/usr/bin:/bin
	! platform_arch >/dev/null 2>&1 || return 1
	[[ ":$(<"$sysctl_path"):" == *:/usr/sbin:* && "$PATH" == /usr/bin:/bin ]]
)

# The real host, from the minimal PATH a GUI-launched process gets.
test_real_host_answers_from_a_minimal_environment() (
	local dir="$TEST_HARNESS_ROOT/library with spaces"
	mkdir -p -- "$dir"
	cp -- "$PLATFORM_LIB" "$dir/platform.sh"
	# shellcheck disable=SC2016  # Expanded by the child shell.
	env -i PATH=/usr/bin:/bin "$BASH" -c '
		set -euo pipefail
		source "$1"
		[[ "$(platform_os)" =~ ^(linux|darwin)$ ]]
		[[ "$(platform_arch)" =~ ^(amd64|arm64)$ ]]
		[[ "$(platform_environment)" =~ ^(wsl|linux|macos)$ ]]
	' _ "$dir/platform.sh"
)

load_installers() {
	source "$ROOT/scripts/lib/installers/logging.sh"
	source "$ROOT/scripts/lib/arch.sh"
	source "$ROOT/scripts/lib/installers/release_cli.sh"
	source "$ROOT/scripts/lib/installers/boost.sh"
	source "$ROOT/scripts/lib/installers/terraform_mcp.sh"
	source "$ROOT/scripts/lib/installers/chrome_headless.sh"
	source "$ROOT/scripts/lib/installers/antigravity.sh"
	source "$ROOT/scripts/lib/installers/github_release.sh"
}

# The exact names both Linux processors resolved to before detection was shared.
test_linux_asset_names_are_unchanged() (
	load_installers
	ldd() { printf 'libc.so.6\n'; }
	local row machine key expected actual
	for row in \
		'x86_64|kubeconform|kubeconform-linux-amd64.tar.gz' \
		'aarch64|kubeconform|kubeconform-linux-arm64.tar.gz' \
		'x86_64|zizmor|zizmor-x86_64-unknown-linux-gnu.tar.gz' \
		'aarch64|zizmor|zizmor-aarch64-unknown-linux-gnu.tar.gz' \
		'x86_64|vale|vale_1.2.3_Linux_64-bit.tar.gz' \
		'aarch64|vale|vale_1.2.3_Linux_arm64.tar.gz' \
		'x86_64|yt_dlp|yt-dlp_linux' \
		'aarch64|yt_dlp|yt-dlp_linux_aarch64' \
		'x86_64|trivy|trivy_1.2.3_Linux-64bit.tar.gz' \
		'aarch64|trivy|trivy_1.2.3_Linux-ARM64.tar.gz'; do
		IFS='|' read -r machine key expected <<<"$row"
		fake_host Linux "$machine" 6.17.0-generic
		actual="$(release_cli_asset_name "$key" v1.2.3)" || return 1
		[[ "$actual" == "$expected" ]] || {
			printf '%s %s: got %s, expected %s\n' "$machine" "$key" "$actual" "$expected" >&2
			return 1
		}
	done
	fake_host Linux x86_64 6.17.0-generic
	[[ "$(boost_platform) $(terraform_mcp_platform) $(chrome_headless_platform) $(_github_arch_suffix)" == 'linux-amd64 linux_amd64 linux64 x86_64' ]] || return 1
	[[ "$(antigravity_platform)" == linux_amd64* ]] || return 1
	fake_host Linux aarch64 6.17.0-generic
	[[ "$(boost_platform) $(terraform_mcp_platform) $(chrome_headless_platform) $(_github_arch_suffix)" == 'linux-arm64 linux_arm64 linux-arm64 arm64' ]] || return 1
	[[ "$(antigravity_platform)" == linux_arm64* ]]
)

# Names published for the releases current on 2026-12-29.
test_mac_asset_names() (
	load_installers
	fake_host Darwin arm64 27.1.0
	local row key expected actual
	for row in 'kubeconform|kubeconform-darwin-arm64.tar.gz' 'tflint|tflint_darwin_arm64.zip' \
		'zizmor|zizmor-aarch64-apple-darwin.tar.gz' 'vale|vale_1.2.3_macOS_arm64.tar.gz' 'yt_dlp|yt-dlp_macos' \
		'trivy|trivy_1.2.3_macOS-ARM64.tar.gz' 'infracost|infracost-darwin-arm64.tar.gz'; do
		IFS='|' read -r key expected <<<"$row"
		actual="$(release_cli_asset_name "$key" v1.2.3)" || return 1
		[[ "$actual" == "$expected" ]] || {
			printf '%s: got %s, expected %s\n' "$key" "$actual" "$expected" >&2
			return 1
		}
	done
	[[ "$(boost_platform) $(_github_arch_suffix) $(chrome_headless_platform) $(antigravity_platform) $(terraform_mcp_platform)" == 'darwin-arm64 arm64 mac-arm64 darwin_arm64 darwin_arm64' ]] || return 1
	_install_lazy_from_github() { printf '%s %s\n' "$@"; }
	[[ "$(install_lazygit_from_github) $(install_lazydocker_from_github)" == 'lazygit darwin lazydocker Darwin' ]]
)

# Any other host must be refused rather than handed a binary for the right
# processor and the wrong system.
test_linux_only_installers_refuse_other_hosts() (
	load_installers
	local query host queries
	for host in 'Darwin arm64' 'Darwin x86_64' 'Linux riscv64'; do
		# shellcheck disable=SC2086  # Two words: kernel and machine.
		fake_host $host 1.0
		queries=(linux_release_arch)
		[[ "$host" == 'Darwin arm64' ]] ||
			queries+=('release_cli_asset_name kubeconform' boost_platform _github_arch_suffix chrome_headless_platform antigravity_platform terraform_mcp_platform)
		for query in "${queries[@]}"; do
			# shellcheck disable=SC2086  # A function name and its argument.
			! $query >/dev/null 2>&1 || {
				printf '%s accepted %s\n' "$query" "$host" >&2
				return 1
			}
		done
	done
)

check 'every simulated host resolves to one os, arch and environment' test_host_table
check 'a Rosetta shell is refused with the command that fixes it' test_rosetta_diagnostic_names_the_fix
check 'Rosetta is detected when /usr/sbin is not on PATH' test_rosetta_is_found_without_sbin_on_path
check 'the real host answers from a minimal environment' test_real_host_answers_from_a_minimal_environment
check 'Linux release asset names are unchanged on both processors' test_linux_asset_names_are_unchanged
check 'Apple Silicon gets the names each project publishes' test_mac_asset_names
check 'installers refuse the hosts they have no assets for' test_linux_only_installers_refuse_other_hosts

finish_tests
