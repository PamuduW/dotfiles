#!/usr/bin/env bash
set -euo pipefail

root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
python3 -I "$root/tests/test_ai_brief.py"

# shellcheck source=scripts/lib/installers/stow.sh
source "$root/scripts/lib/installers/stow.sh"
_dotfiles_managed_targets | grep -Fx 'bin/bin/ai-brief'

home="$(mktemp -d)"
trap 'rm -rf -- "$home"' EXIT
mkdir -p "$home/bin" "$home/other directory"
ln -s "$root/bin/bin/ai-brief" "$home/bin/ai-brief"
cd "$home/other directory"
HOME="$home" PATH="$home/bin:/usr/bin:/bin" bash --noprofile --norc -c 'ai-brief handoff' |
	grep -F 'Write a handoff'
