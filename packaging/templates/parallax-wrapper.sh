#!/usr/bin/env bash
set -euo pipefail

APP_HOME="${XDG_DATA_HOME:-$HOME/.local/share}/parallax"
BIN_DIR="$APP_HOME/bin"

usage() {
  cat <<USAGE
Usage: parallax [command] [args]

Commands:
  ui                 Launch Parallax Host UI (default)
  usb                Stream over an authorized USB cable
  host [args]        Run prlx-hostd directly with optional args
  doctor             Show installation paths and binary status
  help               Show this help
USAGE
}

cmd="${1:-ui}"
case "$cmd" in
  ui)
    if [[ "${PARALLAX_UI_RESTART_DAEMON:-0}" == "1" ]]; then
      pkill -x prlx-hostd >/dev/null 2>&1 || true
    fi
    exec "$BIN_DIR/prlx-host-ui"
    ;;
  usb)
    exec python3 "$BIN_DIR/usb.py"
    ;;
  host)
    shift || true
    exec "$BIN_DIR/prlx-hostd" "$@"
    ;;
  doctor)
    echo "APP_HOME=$APP_HOME"
    echo "BIN_DIR=$BIN_DIR"
    if [[ -x "$BIN_DIR/prlx-host-ui" ]]; then
      echo "prlx-host-ui: OK"
    else
      echo "prlx-host-ui: MISSING"
    fi
    if [[ -x "$BIN_DIR/prlx-hostd" ]]; then
      echo "prlx-hostd: OK"
    else
      echo "prlx-hostd: MISSING"
    fi
    ;;
  help|-h|--help)
    usage
    ;;
  *)
    echo "Unknown command: $cmd" >&2
    usage
    exit 1
    ;;
esac
