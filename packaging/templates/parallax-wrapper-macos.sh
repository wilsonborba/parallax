#!/usr/bin/env bash
# Parallax macOS launcher
set -euo pipefail

APP_HOME="$HOME/Library/Application Support/Parallax"
BIN_DIR="$APP_HOME/bin"

usage() {
  cat <<'USAGE'
Usage: parallax [command] [args]

  ui [args]      Open Parallax Host (default)
  usb            Connect an authorized headset over USB
  host [args]    Run the host daemon
  doctor         Check the installation and required macOS runtimes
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
  version|--version|-V) cat "$APP_HOME/version.json" ;;
  usb)
    shift
    if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
      printf 'Usage: parallax usb\n\nConnect one authorized headset using Android SDK Platform-Tools (adb).\n'
      exit 0
    fi
    [[ "$#" -eq 0 ]] || { printf 'Usage: parallax usb\n' >&2; exit 1; }
    if ! command -v adb >/dev/null 2>&1 && [[ -x "$HOME/Library/Android/sdk/platform-tools/adb" ]]; then
      export PATH="$HOME/Library/Android/sdk/platform-tools:$PATH"
    fi
    command -v adb >/dev/null 2>&1 || {
      printf 'USB requires adb. Install Android SDK Platform-Tools and add adb to PATH: https://developer.android.com/tools/releases/platform-tools\n' >&2; exit 1;
    }
    command -v python3 >/dev/null 2>&1 || {
      printf 'USB requires Python 3. Install Python 3 and add it to PATH.\n' >&2; exit 1;
    }
    [[ -f "$BIN_DIR/usb.py" ]] || { printf 'USB helper is missing; reinstall Parallax.\n' >&2; exit 1; }
    exec python3 "$BIN_DIR/usb.py"
    ;;
  doctor)
    printf 'Parallax home: %s\n' "$APP_HOME"
    for bin in prlx-hostd prlx-host-ui; do
      if [[ -x "$BIN_DIR/$bin" ]]; then printf '%s: OK\n' "$bin"
      else printf '%s: MISSING\n' "$bin"; exit 1; fi
    done
    if [[ "$(uname -m)" == x86_64 ]]; then
      [[ -x "$BIN_DIR/ffmpeg" ]] || { printf 'Bundled FFmpeg is missing; reinstall Parallax.\n' >&2; exit 1; }
      "$BIN_DIR/ffmpeg" -version >/dev/null 2>&1 || { printf 'Bundled FFmpeg cannot load its runtime; reinstall Parallax.\n' >&2; exit 1; }
      printf 'Bundled FFmpeg runtime: OK\n'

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
      export PARALLAX_FFMPEG="$BIN_DIR/ffmpeg"
      [[ -x "$PARALLAX_FFMPEG" ]] || { printf 'Bundled FFmpeg is missing; reinstall Parallax.\n' >&2; exit 1; }
      export PATH="$BIN_DIR:$PATH"

    else
      if ! brew_bin="$(find_brew)" || ! ffmpeg_prefix="$("$brew_bin" --prefix --installed ffmpeg@7 2>/dev/null)" ||
         ! "$brew_bin" --prefix --installed openssl@3 >/dev/null 2>&1; then
        printf 'Parallax requires Homebrew FFmpeg 7 and OpenSSL 3. Run: brew install ffmpeg@7 openssl@3\n' >&2
        exit 1
      fi
      export PARALLAX_FFMPEG="$ffmpeg_prefix/bin/ffmpeg"
      export PATH="$BIN_DIR:$ffmpeg_prefix/bin:$PATH"
    fi
    if [[ "$cmd" == host ]]; then shift; exec "$BIN_DIR/prlx-hostd" "$@"; fi
    if [[ "$#" -gt 0 ]]; then shift; fi
    exec "$BIN_DIR/prlx-host-ui" "$@"
    ;;
  *) printf 'Unknown command: %s\n' "$1" >&2; usage >&2; exit 1 ;;
esac
