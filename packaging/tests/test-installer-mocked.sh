#!/usr/bin/env bash
# Local integration check on Linux: exercise the macOS installer against a
# loopback fixture with platform-specific commands stubbed. Native macOS tests
# are run separately by test-macos-install.sh.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
mkdir -p "$root/.cache/backend-159"
tmp="$(mktemp -d "$root/.cache/backend-159/installer-test.XXXXXXXX")"
server_pid=""
cleanup() { [[ -z "$server_pid" ]] || { kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; }; rm -rf -- "$tmp"; }
trap cleanup EXIT
mkdir -p "$tmp/bin" "$tmp/www" "$tmp/release" "$tmp/home" "$tmp/temp"
cat > "$tmp/bin/uname" <<'MOCK'
#!/bin/sh
case "$1" in -s) echo Darwin;; -m) echo "${TEST_MAC_ARCH:-arm64}";; *) exec /usr/bin/uname "$@";; esac
MOCK
cat > "$tmp/bin/brew" <<'MOCK'
#!/bin/sh
case "$*" in
  --prefix) echo /opt/homebrew;;
  '--prefix --installed ffmpeg@7') echo /opt/homebrew/opt/ffmpeg@7;;
  '--prefix --installed openssl@3') echo /opt/homebrew/opt/openssl@3;;
  *) exit 1;;
esac
MOCK
cat > "$tmp/bin/file" <<'MOCK'
#!/bin/sh
printf '%s: Mach-O 64-bit executable arm64\n' "$1"
MOCK
chmod +x "$tmp/bin/"*
cat > "$tmp/release/prlx-hostd" <<'MOCK'
#!/bin/sh
echo 'Usage: prlx-hostd'
MOCK
cp "$tmp/release/prlx-hostd" "$tmp/release/prlx-host-ui"
cp "$root/packaging/templates/parallax-wrapper-macos.sh" "$tmp/release/parallax"
cp "$root/README.md" "$root/LICENSE" "$tmp/release/"
mkdir "$tmp/release/LICENSES"
cp "$root/LICENSES/Ubuntu-Font-Licence-1.0.txt" "$root/LICENSES/NotoSansThai-OFL-1.1.txt" "$tmp/release/LICENSES/"
printf '%s\n' '{"version":"0.3.0","deployed_at":null}' > "$tmp/release/version.json"
cp "$root/install.sh" "$tmp/www/install.sh"
archive=parallax-macos-experimental-arm64.tar.gz
tar -czf "$tmp/www/$archive" -C "$tmp/release" .
(cd "$tmp/www" && shasum -a 256 "$archive" > "$archive.sha256")
python3 -u - "$tmp/www" "$tmp/port" <<'PY' >"$tmp/http.log" 2>&1 &
import functools, http.server, socketserver, sys
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
with socketserver.TCPServer(('127.0.0.1', 0), handler) as server:
    with open(sys.argv[2], 'w') as out: out.write(str(server.server_address[1]))
    server.serve_forever()
PY
server_pid=$!
for _ in {1..100}; do [[ -s "$tmp/port" ]] && break; sleep 0.1; done
[[ -s "$tmp/port" ]] || { cat "$tmp/http.log" >&2; exit 1; }
base="http://127.0.0.1:$(cat "$tmp/port")"
run_installer() {
  curl -fsSL "$base/install.sh" | env PATH="$tmp/bin:$PATH" HOME="$tmp/home" TMPDIR="$tmp/temp" \
    PARALLAX_INSTALL_TESTING=1 PARALLAX_TEST_RELEASE_BASE="$base" bash
}
run_installer
run_installer
app="$tmp/home/Library/Application Support/Parallax"
cmp "$app/bin/prlx-hostd" "$tmp/release/prlx-hostd"
(cd / && HOME="$tmp/home" PATH="$tmp/bin:$PATH" "$tmp/home/.local/bin/parallax" version | grep -F '0.3.0')
HOME="$tmp/home" PATH="$tmp/bin:$PATH" "$tmp/home/.local/bin/parallax" doctor
printf '%064d  %s\n' 0 "$archive" > "$tmp/www/$archive.sha256"
if run_installer >"$tmp/checksum.log" 2>&1; then echo 'Bad checksum was accepted' >&2; exit 1; fi
cmp "$app/bin/prlx-hostd" "$tmp/release/prlx-hostd"
printf 'unexpected\n' > "$tmp/release/unexpected"
tar -czf "$tmp/www/$archive" -C "$tmp/release" .
(cd "$tmp/www" && shasum -a 256 "$archive" > "$archive.sha256")
if run_installer >"$tmp/layout.log" 2>&1; then echo 'Unexpected archive contents were accepted' >&2; exit 1; fi
cmp "$app/bin/prlx-hostd" "$tmp/release/prlx-hostd"
if env PATH="$tmp/bin:$PATH" HOME="$tmp/home" TEST_MAC_ARCH=ppc64 PARALLAX_INSTALL_TESTING=1 \
  PARALLAX_TEST_RELEASE_BASE="$base" bash "$root/install.sh" >"$tmp/arch.log" 2>&1; then
  echo 'Unsupported architecture was accepted' >&2; exit 1
fi
grep -F 'Unsupported macOS architecture' "$tmp/arch.log"
if env PATH="$tmp/bin:$PATH" HOME="$tmp/home" PARALLAX_INSTALL_TESTING=1 \
  PARALLAX_TEST_RELEASE_BASE=http://example.com:1234 bash "$root/install.sh" >"$tmp/base.log" 2>&1; then
  echo 'Non-loopback test URL was accepted' >&2; exit 1
fi
echo 'Mocked macOS installer fresh/repeat, checksum and loopback checks passed.'
