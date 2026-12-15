#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cmp "$repo_root/install.sh" "$repo_root/page/install.sh"
cmp "$repo_root/install.sh" "$repo_root/page/web/install.sh"
bash -s -- --help < "$repo_root/install.sh" | grep -Fq 'Parallax installer'

tmpdir="$(mktemp -d)"
trap 'rm -rf -- "$tmpdir"' EXIT
export XDG_CONFIG_HOME="$tmpdir/config" XDG_BIN_HOME="$tmpdir/bin"
mkdir -p "$XDG_CONFIG_HOME/systemd/user" "$XDG_BIN_HOME"
source "$repo_root/install.sh"
cp "$repo_root/packaging/prlx-hostd.service" "$XDG_CONFIG_HOME/systemd/user/prlx-hostd.service"
sed -i 's|^ExecStart=.*|ExecStart="/home/test/.local/share/parallax/bin/prlx-hostd"|' "$XDG_CONFIG_HOME/systemd/user/prlx-hostd.service"
cp "$repo_root/packaging/templates/parallax-wrapper.sh" "$XDG_BIN_HOME/parallax"
check_legacy_user_install
printf '%s\n' 'custom launcher' > "$XDG_BIN_HOME/parallax"
if (check_legacy_user_install) >/dev/null 2>&1; then
  echo 'Custom launcher was not detected' >&2
  exit 1
fi
echo 'Installer checks passed.'
