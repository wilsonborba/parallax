#!/usr/bin/env bash
# Exercise Debian 13 binary-install path without changing the host's apt database.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
source /etc/os-release
[[ "$ID" == debian && "$VERSION_ID" == 13 && "$(dpkg --print-architecture)" == amd64 ]] || {
  echo 'Debian 13 amd64 is required for this test.' >&2; exit 1;
}
mkdir -p "$root/.cache/backend-159"
tmp="$(mktemp -d "$root/.cache/backend-159/debian-install.XXXXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/fixture" "$tmp/home" "$tmp/temp"
file=parallax-host_0.3.0_amd64.deb
printf 'isolated dummy package\n' > "$tmp/fixture/$file"
(cd "$tmp/fixture" && sha256sum "$file" > "$file.sha256")
cat > "$tmp/bin/curl" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
url=""; output=""
while [[ $# -gt 0 ]]; do
  case "$1" in -o) output="$2"; shift 2;; https://*) url="$1"; shift;; *) shift;; esac
done
[[ "$url" == https://github.com/wilsonborba/parallax/releases/download/v0.3.0/parallax-host_0.3.0_amd64.deb* ]]
cp "$TEST_FIXTURE/${url##*/}" "$output"
MOCK
cat > "$tmp/bin/sudo" <<'MOCK'
#!/bin/sh
exec "$@"
MOCK
cat > "$tmp/bin/apt-get" <<'MOCK'
#!/bin/sh
printf '%s\n' "$*" >> "$TEST_APT_LOG"
MOCK
cat > "$tmp/bin/systemctl" <<'MOCK'
#!/bin/sh
exit 1
MOCK
chmod +x "$tmp/bin/"*
env PATH="$tmp/bin:$PATH" HOME="$tmp/home" TMPDIR="$tmp/temp" XDG_BIN_HOME="$tmp/home/bin" \
  XDG_CONFIG_HOME="$tmp/home/config" TEST_FIXTURE="$tmp/fixture" TEST_APT_LOG="$tmp/apt.log" \
  bash "$root/install.sh" > "$tmp/install.log"
grep -Fx 'update' "$tmp/apt.log"
grep -F 'install -y --no-install-recommends ' "$tmp/apt.log"
grep -F 'Installation completed in mode: deb' "$tmp/install.log"
echo 'Debian 13 installer binary path passed with apt changes isolated.'
