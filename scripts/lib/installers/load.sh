# shellcheck shell=bash
# shellcheck disable=SC1091  # Installer modules are resolved relative to this loader.

_INSTALL_LIB_DIR="$(cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=scripts/lib/github_token.sh
source "$(cd -- "$_INSTALL_LIB_DIR/.." && pwd)/github_token.sh"
# shellcheck source=scripts/lib/github_api.sh
source "$(cd -- "$_INSTALL_LIB_DIR/.." && pwd)/github_api.sh"

# shellcheck source=scripts/lib/installers/logging.sh
source "$_INSTALL_LIB_DIR/logging.sh"
# shellcheck source=scripts/lib/installers/remote_script.sh
source "$_INSTALL_LIB_DIR/remote_script.sh"
# shellcheck source=scripts/lib/installers/apt.sh
source "$_INSTALL_LIB_DIR/apt.sh"
# shellcheck source=scripts/lib/installers/brew.sh
source "$_INSTALL_LIB_DIR/brew.sh"
# shellcheck source=scripts/lib/installers/github_release.sh
source "$_INSTALL_LIB_DIR/github_release.sh"
# shellcheck source=scripts/lib/installers/docker.sh
source "$_INSTALL_LIB_DIR/docker.sh"
# shellcheck source=scripts/lib/installers/cli_tools.sh
source "$_INSTALL_LIB_DIR/cli_tools.sh"
# shellcheck source=scripts/lib/installers/graphify.sh
source "$_INSTALL_LIB_DIR/graphify.sh"
# shellcheck source=scripts/lib/installers/boost.sh
source "$_INSTALL_LIB_DIR/boost.sh"
# shellcheck source=scripts/lib/installers/release_cli.sh
source "$_INSTALL_LIB_DIR/release_cli.sh"
# shellcheck source=scripts/lib/installers/terraform_mcp.sh
source "$_INSTALL_LIB_DIR/terraform_mcp.sh"
# shellcheck source=scripts/lib/installers/npm_cli.sh
source "$_INSTALL_LIB_DIR/npm_cli.sh"
# shellcheck source=scripts/lib/installers/chrome_headless.sh
source "$_INSTALL_LIB_DIR/chrome_headless.sh"
# shellcheck source=scripts/lib/installers/antigravity.sh
source "$_INSTALL_LIB_DIR/antigravity.sh"
# shellcheck source=scripts/lib/installers/fonts.sh
source "$_INSTALL_LIB_DIR/fonts.sh"
# shellcheck source=scripts/lib/installers/obsidian.sh
source "$_INSTALL_LIB_DIR/obsidian.sh"
# shellcheck source=scripts/lib/installers/stow.sh
source "$_INSTALL_LIB_DIR/stow.sh"
