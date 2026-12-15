#!/usr/bin/env bash
# Run on a native macOS CI runner after building the exact release archive.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
[[ "$(uname -s)" == Darwin ]] || { echo 'macOS runner required' >&2; exit 1; }
arch="$(uname -m)"
case "$arch" in arm64|x86_64) ;; *) echo 'Unsupported runner architecture' >&2; exit 1 ;; esac
archive="parallax-macos-experimental-$arch.tar.gz"
fixture="$(mktemp -d "${TMPDIR:-/tmp}/parallax-ci.XXXXXXXX")"
server_pid=""
daemon_pid=""
cleanup() {
  [[ -z "$daemon_pid" ]] || { kill "$daemon_pid" 2>/dev/null || true; wait "$daemon_pid" 2>/dev/null || true; }
  [[ -z "$server_pid" ]] || { kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; }
  rm -rf -- "$fixture"
}
trap cleanup EXIT
mkdir -p "$fixture/www" "$fixture/home" "$fixture/work" "$fixture/expected"
tar -xzf "$root/host/target/$archive" -C "$fixture/expected"
cp "$root/install.sh" "$fixture/www/install.sh"
cp "$root/host/target/$archive" "$root/host/target/$archive.sha256" "$fixture/www/"
cmp "$root/install.sh" "$root/page/install.sh"
cmp "$root/install.sh" "$root/page/web/install.sh"
python3 -u - "$fixture/www" "$fixture/port" <<'PY' >"$fixture/http.log" 2>&1 &
import functools, http.server, socketserver, sys
handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1])
with socketserver.TCPServer(('127.0.0.1', 0), handler) as server:
    with open(sys.argv[2], 'w') as out:
        out.write(str(server.server_address[1]))
    server.serve_forever()
PY
server_pid=$!
for _ in {1..100}; do [[ -s "$fixture/port" ]] && break; sleep 0.1; done
[[ -s "$fixture/port" ]] || { cat "$fixture/http.log" >&2; exit 1; }
base="http://127.0.0.1:$(cat "$fixture/port")"
run_installer() {
  curl -fsSL "$base/install.sh" | env HOME="$fixture/home" PARALLAX_INSTALL_TESTING=1 PARALLAX_TEST_RELEASE_BASE="$base" bash
}
run_installer
run_installer
launcher="$fixture/home/.local/bin/parallax"
app_home="$fixture/home/Library/Application Support/Parallax"
test -x "$launcher"
cmp "$app_home/bin/prlx-hostd" "$fixture/expected/prlx-hostd"
cmp "$app_home/bin/prlx-host-ui" "$fixture/expected/prlx-host-ui"
cmp "$app_home/bin/usb.py" "$root/packaging/usb.py"
app_bundle="$fixture/home/Applications/Parallax Host.app"
test -x "$app_bundle/Contents/MacOS/parallax-host"
# The installer signs the bundle, which changes its Mach-O executable. Verify
# its architecture, bundle signature and actual launcher behavior below instead.
cmp "$fixture/expected/parallax-logo.png" "$root/page/assets/img/logo.png"
file "$app_bundle/Contents/MacOS/parallax-host" | grep -F "$arch"
test -s "$app_bundle/Contents/Resources/AppIcon.icns"
plutil -lint "$app_bundle/Contents/Info.plist"
/usr/bin/codesign --verify --strict "$app_bundle"
/usr/bin/codesign -dv "$app_bundle" 2>&1 | grep -F 'Identifier=com.asodya.parallax.host'
[[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app_bundle/Contents/Info.plist")" == com.asodya.parallax.host ]]
HOME="$fixture/home" "$launcher" usb --help | grep -F 'Usage: parallax usb'
HOME="$fixture/home" "$launcher" ui --help | grep -F 'Usage: prlx-host-ui'
HOME="$fixture/home" "$app_bundle/Contents/MacOS/parallax-host" --help | grep -F 'Usage: prlx-host-ui'
mkdir "$fixture/usb-bin"
printf '#!/bin/sh\nexit 0\n' > "$fixture/usb-bin/adb"
printf '#!/bin/sh\nprintf "USB_HELPER=%%s\\n" "$1"\n' > "$fixture/usb-bin/python3"
chmod +x "$fixture/usb-bin/adb" "$fixture/usb-bin/python3"
HOME="$fixture/home" PATH="$fixture/usb-bin:$PATH" "$launcher" usb | grep -F "USB_HELPER=$app_home/bin/usb.py"
# Finder and terminals need not inherit Android SDK platform-tools in PATH.
mkdir -p "$fixture/home/Library/Android/sdk/platform-tools" "$fixture/minimal-bin"
cp "$fixture/usb-bin/adb" "$fixture/home/Library/Android/sdk/platform-tools/adb"
cp "$fixture/usb-bin/python3" "$fixture/minimal-bin/python3"
ln -s /bin/bash "$fixture/minimal-bin/bash"
HOME="$fixture/home" PATH="$fixture/minimal-bin" "$launcher" usb | grep -F "USB_HELPER=$app_home/bin/usb.py"
cmp "$app_home/LICENSE" "$root/LICENSE"
cmp "$app_home/LICENSES/Ubuntu-Font-Licence-1.0.txt" "$root/LICENSES/Ubuntu-Font-Licence-1.0.txt"
cmp "$app_home/LICENSES/NotoSansThai-OFL-1.1.txt" "$root/LICENSES/NotoSansThai-OFL-1.1.txt"
file "$app_home/bin/prlx-hostd" "$app_home/bin/prlx-host-ui" | grep -F "$arch"
otool -L "$app_home/bin/prlx-hostd" "$app_home/bin/prlx-host-ui"
HOME="$fixture/home" "$launcher" doctor
HOME="$fixture/home" "$launcher" host --help | grep -F 'Usage: prlx-hostd'
"$app_home/bin/prlx-host-ui" --help | grep -F 'Usage:'
"$app_home/bin/prlx-host-ui" --version | grep -F 'Parallax Host v'
# Metadata is independent of the caller's working directory.
(cd "$fixture/work" && HOME="$fixture/home" "$launcher" version > "$fixture/version.json")
cmp "$fixture/version.json" "$app_home/version.json"
python3 - "$fixture/version.json" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
assert data['version'] and isinstance(data['version'], str)
PY
# Run the actual installed daemon, then query its embedded release version.
pushd "$fixture/work" >/dev/null
env HOME="$fixture/home" PRLX_SOCKET_PATH=./status.sock PARALLAX_VERSION_ADDR=127.0.0.1:0 \
  "$launcher" host --software --control-bind 127.0.0.1:0 > "$fixture/host.log" 2>&1 &
daemon_pid=$!
popd >/dev/null
for _ in {1..200}; do
  grep -q 'Local version listener bound on' "$fixture/host.log" && break
  kill -0 "$daemon_pid" 2>/dev/null || { cat "$fixture/host.log" >&2; exit 1; }
  sleep 0.1
done
version_addr="$(sed -n 's/.*Local version listener bound on \([^ ]*\).*/\1/p' "$fixture/host.log" | head -n 1)"
[[ -n "$version_addr" ]] || { cat "$fixture/host.log" >&2; exit 1; }
curl -fsS "http://$version_addr/version" > "$fixture/live-version.json"
python3 - "$fixture/version.json" "$fixture/live-version.json" <<'PY'
import json, sys
with open(sys.argv[1]) as f: packaged = json.load(f)
with open(sys.argv[2]) as f: live = json.load(f)['data']
assert live['version'] == packaged['version']
assert live['deployed_at'] == packaged['deployed_at']
PY
kill "$daemon_pid"
wait "$daemon_pid" || true
daemon_pid=""
# A bad checksum must fail without replacing the working install.
printf '%064d  %s\n' 0 "$archive" > "$fixture/www/$archive.sha256"
if run_installer >"$fixture/bad-checksum.log" 2>&1; then
  echo 'Installer accepted a bad checksum' >&2; exit 1
fi
cmp "$app_home/bin/prlx-hostd" "$fixture/expected/prlx-hostd"
echo "macOS $arch fresh/repeat install, checksum and native startup checks passed."
