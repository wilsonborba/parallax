#!/usr/bin/env bash
# Local integration check on Linux: exercise the macOS installer against a
# loopback fixture with platform-specific commands stubbed. Native macOS tests
# are run separately by test-macos-install.sh.
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/parallax-installer-test.XXXXXXXX")"
server_pid=""
cleanup() { [[ -z "$server_pid" ]] || { kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; }; rm -rf -- "$tmp"; }
trap cleanup EXIT
mkdir -p "$tmp/bin" "$tmp/www" "$tmp/release" "$tmp/home" "$tmp/temp"
cat > "$tmp/bin/uname" <<'MOCK'
#!/bin/sh
case "$1" in -s) echo Darwin;; -m) echo "${TEST_MAC_ARCH:-arm64}";; *) exit 1;; esac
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
printf '%s: Mach-O 64-bit executable %s\n' "$1" "${TEST_MAC_ARCH:-arm64}"
MOCK
cat > "$tmp/bin/sips" <<'MOCK'
#!/bin/sh
cp "$4" "$6"
MOCK
cat > "$tmp/bin/iconutil" <<'MOCK'
#!/bin/sh
cp "$3/icon_16x16.png" "$5"
MOCK
cat > "$tmp/bin/adb" <<'MOCK'
#!/bin/sh
exit 0
MOCK
cat > "$tmp/bin/codesign" <<'MOCK'
#!/bin/sh
[ "${TEST_CODESIGN_FAIL:-}" != 1 ] || exit 1
for last do :; done
if [ "${TEST_CODESIGN_FAIL:-}" = final ] && [ "$1" = --verify ]; then
  case "$last" in */Applications/Parallax\ Host.app) exit 1 ;; esac
fi
case "$1" in
  --force) printf 'mock signature\n' > "$last/Contents/.mock-signature" ;;
  --verify) test -f "$last/Contents/.mock-signature" ;;
  *) exit 1 ;;
esac
MOCK
chmod +x "$tmp/bin/"*
cat > "$tmp/release/prlx-hostd" <<'MOCK'
#!/bin/sh
echo 'Usage: prlx-hostd'
printf 'ffmpeg=%s\n' "${PARALLAX_FFMPEG:-unset}"
MOCK
cp "$tmp/release/prlx-hostd" "$tmp/release/prlx-host-ui"
cc -Wall -Wextra -Werror -o "$tmp/release/parallax-app-launcher" "$root/packaging/macos-app-launcher.c"
cp "$root/packaging/templates/parallax-wrapper-macos.sh" "$tmp/release/parallax"
cp "$root/packaging/usb.py" "$tmp/release/usb.py"
cp "$root/page/assets/img/logo.png" "$tmp/release/parallax-logo.png"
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
    PARALLAX_INSTALL_TESTING=1 PARALLAX_TEST_RELEASE_BASE="$base" PARALLAX_TEST_CODESIGN="$tmp/bin/codesign" bash
}
run_installer
run_installer
app="$tmp/home/Library/Application Support/Parallax"
cmp "$app/bin/prlx-hostd" "$tmp/release/prlx-hostd"
cmp "$app/bin/usb.py" "$root/packaging/usb.py"
app_bundle="$tmp/home/Applications/Parallax Host.app"
test -x "$app_bundle/Contents/MacOS/parallax-host"
cmp "$app_bundle/Contents/MacOS/parallax-host" "$tmp/release/parallax-app-launcher"
test -s "$app_bundle/Contents/Resources/AppIcon.icns"
test -f "$app_bundle/Contents/.mock-signature"
grep -Fq '<string>com.asodya.parallax.host</string>' "$app_bundle/Contents/Info.plist"
HOME="$tmp/home" PATH="$tmp/bin:$PATH" "$tmp/home/.local/bin/parallax" usb --help | grep -F 'Usage: parallax usb'
HOME="$tmp/home" PATH="$tmp/bin:$PATH" "$tmp/home/.local/bin/parallax" ui --help | grep -F 'Usage: prlx-hostd'
HOME="$tmp/home" PATH="$tmp/bin:$PATH" "$app_bundle/Contents/MacOS/parallax-host" --help | grep -F 'Usage: prlx-hostd'
mkdir "$tmp/usb-bin"
cat > "$tmp/usb-bin/python3" <<'MOCK'
#!/bin/sh
printf 'USB_HELPER=%s\n' "$1"
MOCK
chmod +x "$tmp/usb-bin/python3"
HOME="$tmp/home" PATH="$tmp/usb-bin:$tmp/bin:$PATH" "$tmp/home/.local/bin/parallax" usb | grep -F "USB_HELPER=$app/bin/usb.py"
(cd / && HOME="$tmp/home" PATH="$tmp/bin:$PATH" "$tmp/home/.local/bin/parallax" version | grep -F '0.3.0')
HOME="$tmp/home" PATH="$tmp/bin:$PATH" "$tmp/home/.local/bin/parallax" doctor
HOME="$tmp/home" PATH="$tmp/bin:$PATH" "$tmp/home/.local/bin/parallax" host --help | grep -F 'ffmpeg=/opt/homebrew/opt/ffmpeg@7/bin/ffmpeg'
# Optional USB dependencies produce actionable errors instead of launching adb.
mkdir "$tmp/noadb"
ln -s "$(command -v bash)" "$tmp/noadb/bash"
if HOME="$tmp/home" PATH="$tmp/noadb" "$tmp/home/.local/bin/parallax" usb >"$tmp/noadb.log" 2>&1; then
  echo 'USB started without adb' >&2; exit 1
fi
grep -F 'Android SDK Platform-Tools' "$tmp/noadb.log"
# A conventional macOS SDK installation is found without PATH configuration.
mkdir -p "$tmp/home/Library/Android/sdk/platform-tools"
cp "$tmp/bin/adb" "$tmp/home/Library/Android/sdk/platform-tools/adb"
ln -s "$tmp/usb-bin/python3" "$tmp/noadb/python3"
HOME="$tmp/home" PATH="$tmp/noadb" "$tmp/home/.local/bin/parallax" usb | grep -F "USB_HELPER=$app/bin/usb.py"
# Fail or interrupt after moving the old Finder app: restore all three targets
# and retain unrelated preferences in the user's Parallax home.
printf '\n# original installed daemon\n' >> "$app/bin/prlx-hostd"
printf '\n# original installed launcher\n' >> "$tmp/home/.local/bin/parallax"
printf '\n<!-- original app -->\n' >> "$app_bundle/Contents/Info.plist"
printf 'keep preferences\n' > "$app/custom-preferences.json"
cp "$app/bin/prlx-hostd" "$tmp/old-host"
cp "$tmp/home/.local/bin/parallax" "$tmp/old-launcher"
cp "$app_bundle/Contents/Info.plist" "$tmp/old-app-plist"
cat > "$tmp/bin/mv" <<'MOCK'
#!/bin/sh
case "$1" in
  */new.app)
    case "${TEST_FAIL_SWAP:-}" in
      fail) exit 1 ;;
      signal) kill -TERM "$PPID"; exit 1 ;;
    esac ;;
esac
exec /bin/mv "$@"
MOCK
chmod +x "$tmp/bin/mv"
for failure in fail signal; do
  if TEST_FAIL_SWAP="$failure" run_installer >"$tmp/rollback-$failure.log" 2>&1; then
    echo "Installer did not fail during $failure test" >&2; exit 1
  fi
  cmp "$app/bin/prlx-hostd" "$tmp/old-host" || { cat "$tmp/rollback-$failure.log" >&2; exit 1; }
  cmp "$tmp/home/.local/bin/parallax" "$tmp/old-launcher"
  cmp "$app_bundle/Contents/Info.plist" "$tmp/old-app-plist"
  grep -Fx 'keep preferences' "$app/custom-preferences.json"
  for parent in "$tmp/home/Library/Application Support" "$tmp/home/Applications" "$tmp/home/.local/bin"; do
    if find "$parent" -maxdepth 1 -name '.parallax-install.*' | grep -q .; then
      echo "Installer left transaction files in $parent" >&2; exit 1
    fi
  done
done
rm "$tmp/bin/mv"
# Failed signing before the swap and failed verification after it both roll back.
for sign_failure in 1 final; do
  if TEST_CODESIGN_FAIL="$sign_failure" run_installer >"$tmp/signing-failure-$sign_failure.log" 2>&1; then
    echo 'Installer accepted a failed Finder app signature' >&2; exit 1
  fi
  cmp "$app/bin/prlx-hostd" "$tmp/old-host"
  cmp "$tmp/home/.local/bin/parallax" "$tmp/old-launcher"
  cmp "$app_bundle/Contents/Info.plist" "$tmp/old-app-plist"
  grep -Fx 'keep preferences' "$app/custom-preferences.json"
done
cp "$tmp/release/prlx-hostd" "$app/bin/prlx-hostd"
# Intel's installed runtime must work without Homebrew or MacPorts on the client.
cp -R "$tmp/release" "$tmp/intel-release"
mkdir "$tmp/intel-release/lib" "$tmp/intel-home"
cp "$tmp/release/prlx-hostd" "$tmp/intel-release/ffmpeg"
for name in libavcodec.61.dylib libavdevice.61.dylib libavfilter.10.dylib libavformat.61.dylib libavutil.59.dylib libswresample.5.dylib libswscale.8.dylib libx264.165.dylib; do
  printf 'mock shared library %s\n' "$name" > "$tmp/intel-release/lib/$name"
done
for name in FFmpeg-COPYING.GPLv3 x264-COPYING OpenSSL-APACHE-2.0.txt Intel-runtime-SOURCES.txt; do
  printf 'mock notice %s\n' "$name" > "$tmp/intel-release/LICENSES/$name"
done
intel_archive=parallax-macos-experimental-x86_64.tar.gz
tar -czf "$tmp/www/$intel_archive" -C "$tmp/intel-release" .
(cd "$tmp/www" && shasum -a 256 "$intel_archive" > "$intel_archive.sha256")
curl -fsSL "$base/install.sh" | env PATH="$tmp/bin:$PATH" HOME="$tmp/intel-home" TMPDIR="$tmp/temp" \
  TEST_MAC_ARCH=x86_64 PARALLAX_INSTALL_TESTING=1 PARALLAX_TEST_RELEASE_BASE="$base" PARALLAX_TEST_CODESIGN="$tmp/bin/codesign" bash
intel_app="$tmp/intel-home/Library/Application Support/Parallax"
cmp "$intel_app/bin/ffmpeg" "$tmp/intel-release/ffmpeg"
for name in libavcodec.61.dylib libavdevice.61.dylib libavfilter.10.dylib libavformat.61.dylib libavutil.59.dylib libswresample.5.dylib libswscale.8.dylib libx264.165.dylib; do
  cmp "$intel_app/lib/$name" "$tmp/intel-release/lib/$name"
done
HOME="$tmp/intel-home" TEST_MAC_ARCH=x86_64 PATH="$tmp/bin:$PATH" "$tmp/intel-home/.local/bin/parallax" doctor | grep -F 'Bundled FFmpeg runtime: OK'
HOME="$tmp/intel-home" TEST_MAC_ARCH=x86_64 PATH="$tmp/bin:$PATH" "$tmp/intel-home/.local/bin/parallax" host --help | grep -F "ffmpeg=$intel_app/bin/ffmpeg"
# Never overwrite a similarly named application belonging to someone else.
mkdir -p "$tmp/other-home/Applications/Parallax Host.app/Contents"
printf 'unrelated app\n' > "$tmp/other-home/Applications/Parallax Host.app/Contents/Info.plist"
if curl -fsSL "$base/install.sh" | env PATH="$tmp/bin:$PATH" HOME="$tmp/other-home" TMPDIR="$tmp/temp" \
  PARALLAX_INSTALL_TESTING=1 PARALLAX_TEST_RELEASE_BASE="$base" PARALLAX_TEST_CODESIGN="$tmp/bin/codesign" bash >"$tmp/collision.log" 2>&1; then
  echo 'Installer replaced an unrelated application' >&2; exit 1
fi
grep -F 'not a Parallax Host installation' "$tmp/collision.log"
grep -Fx 'unrelated app' "$tmp/other-home/Applications/Parallax Host.app/Contents/Info.plist"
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
