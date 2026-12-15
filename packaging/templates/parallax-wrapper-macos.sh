#!/usr/bin/env bash
# Parallax macOS launcher
set -euo pipefail

APP_HOME="$HOME/Library/Application Support/Parallax"
BIN_DIR="$APP_HOME/bin"

usage() {
  cat <<'USAGE'
Usage: parallax [command] [args]

  ui             Open Parallax Host (default)
  host [args]    Run the host daemon
  doctor         Check the installation and required Homebrew runtimes
  version        Show installed release metadata
  help           Show this help
USAGE
}

find_brew() {
  local expected
  case "$(uname -m)" in arm64) expected=/opt/homebrew ;; x86_64) expected=/usr/local ;; *) return 1 ;; esac
  if [[ -x "$expected/bin/brew" ]]; then printf '%s\n' "$expected/bin/brew"
  elif command -v brew >/dev/null 2>&1 && [[ "$(brew --prefix)" == "$expected" ]]; then command -v brew
  else return 1
  fi
}

case "${1:-ui}" in
  help|-h|--help) usage ;;
  version) cat "$APP_HOME/version.json" ;;
  doctor)
    printf 'Parallax home: %s\n' "$APP_HOME"
    for bin in prlx-hostd prlx-host-ui; do
      if [[ -x "$BIN_DIR/$bin" ]]; then printf '%s: OK\n' "$bin"
      else printf '%s: MISSING\n' "$bin"; exit 1; fi
    done
    if [[ "$(uname -m)" == x86_64 ]]; then
      [[ -r /opt/local/libexec/ffmpeg7/lib/libavcodec.61.dylib && -r /opt/local/libexec/openssl3/lib/libssl.3.dylib && -r /opt/local/libexec/openssl3/lib/libcrypto.3.dylib ]] || {
        printf 'MacPorts FFmpeg 7 or OpenSSL 3 is missing. Run: sudo port -b install ffmpeg7 openssl3\n' >&2; exit 1;
      }
      printf 'MacPorts FFmpeg 7 and OpenSSL 3: OK\n'
    else
      if brew_bin="$(find_brew)" && "$brew_bin" --prefix --installed ffmpeg@7 >/dev/null 2>&1 &&
         "$brew_bin" --prefix --installed openssl@3 >/dev/null 2>&1; then
        printf 'Homebrew FFmpeg 7 and OpenSSL 3: OK\n'
      else
        printf 'Homebrew FFmpeg 7 or OpenSSL 3 missing. Run: brew install ffmpeg@7 openssl@3\n' >&2
        exit 1
      fi
    fi
    printf 'Screen Recording permission is required for the app or Terminal launching Parallax.\n'
    ;;
  ui|host)
    cmd="${1:-ui}"
    if [[ "$(uname -m)" == x86_64 ]]; then
      [[ -r /opt/local/libexec/ffmpeg7/lib/libavcodec.61.dylib && -r /opt/local/libexec/openssl3/lib/libssl.3.dylib && -r /opt/local/libexec/openssl3/lib/libcrypto.3.dylib ]] || {
        printf 'Parallax requires MacPorts FFmpeg 7 and OpenSSL 3. Run: sudo port -b install ffmpeg7 openssl3\n' >&2; exit 1;
      }
      export PATH="$BIN_DIR:/opt/local/libexec/ffmpeg7/bin:/opt/local/bin:$PATH"
    else
      if ! brew_bin="$(find_brew)" || ! ffmpeg_prefix="$("$brew_bin" --prefix --installed ffmpeg@7 2>/dev/null)" ||
         ! "$brew_bin" --prefix --installed openssl@3 >/dev/null 2>&1; then
        printf 'Parallax requires Homebrew FFmpeg 7 and OpenSSL 3. Run: brew install ffmpeg@7 openssl@3\n' >&2
        exit 1
      fi
      export PATH="$BIN_DIR:$ffmpeg_prefix/bin:$PATH"
    fi
    if [[ "$cmd" == host ]]; then shift; exec "$BIN_DIR/prlx-hostd" "$@"; fi
    exec "$BIN_DIR/prlx-host-ui"
    ;;
  *) printf 'Unknown command: %s\n' "$1" >&2; usage >&2; exit 1 ;;
esac
