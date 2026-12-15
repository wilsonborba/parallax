#!/usr/bin/env bash
set -euo pipefail

REPO_URL="${PARALLAX_REPO_URL:-https://github.com/wilsonborba/parallax.git}"
REPO_BRANCH="${PARALLAX_REPO_BRANCH:-v0.3.0}"
WORK_DIR="${PARALLAX_WORK_DIR:-$HOME/.local/share/parallax-installer}"
SRC_DIR="$WORK_DIR/src"
MODE="deb"
RUN_AFTER_INSTALL=0
SUDO=""

say() {
  printf '[parallax-install] %s\n' "$*"
}

fail() {
  printf '[parallax-install] ERROR: %s\n' "$*" >&2
  exit 1
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1
}

usage() {
  cat <<'USAGE'
Parallax installer (Debian/Ubuntu only)

Usage:
  bash install.sh [--mode deb|cargo|source] [--run]

Modes:
  deb     Install the released Debian 13 amd64 package or build for this system (default).
  cargo   Clone/update repo, cargo-install binaries, and install launcher/icon for current user.
  source  Build a Debian package from the selected source revision.

Examples:
  curl -fsSL https://parallax.asodya.com/install.sh | bash
  curl -fsSL https://parallax.asodya.com/install.sh | bash -s -- --mode cargo --run

Environment overrides:
  PARALLAX_REPO_URL
  PARALLAX_REPO_BRANCH
  PARALLAX_WORK_DIR
USAGE
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --mode)
        MODE="${2:-}"
        shift 2
        ;;
      --run)
        RUN_AFTER_INSTALL=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        fail "Invalid argument: $1"
        ;;
    esac
  done

  case "$MODE" in
    deb|cargo|source) ;;
    *) fail "Invalid mode: $MODE (use deb, cargo, or source)." ;;
  esac
}

check_debian_like() {
  if [[ -f /etc/os-release ]]; then
    # shellcheck disable=SC1091
    source /etc/os-release
    case "${ID:-}" in
      debian|ubuntu|linuxmint|pop|zorin) return ;;
    esac
    case "${ID_LIKE:-}" in
      *debian*) return ;;
    esac
  fi
  fail "This installer supports Debian/Ubuntu and Debian-like distributions only."
}

resolve_sudo() {
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    SUDO=""
    return
  fi
  if need_cmd sudo; then
    SUDO="sudo"
    return
  fi
  fail "sudo not found. Run as root or install sudo."
}

install_base_apt_deps() {
  local pkgs=(ca-certificates curl git)
  say "Installing base dependencies (apt)..."
  $SUDO apt-get update
  $SUDO apt-get install -y "${pkgs[@]}"
}

sync_repo() {
  mkdir -p "$WORK_DIR"
  SRC_DIR="$(mktemp -d "$WORK_DIR/source.XXXXXXXX")"
  trap 'rm -rf -- "$SRC_DIR"' EXIT
  git clone --quiet --depth 1 --branch "$REPO_BRANCH" "$REPO_URL" "$SRC_DIR"
}

ensure_repo_layout() {
  local required_file
  case "$MODE" in
    deb|source) required_file="packaging/build-deb.sh" ;;
    cargo) required_file="host/Cargo.toml" ;;
    *) fail "Unsupported mode while validating repository layout: $MODE" ;;
  esac

  [[ -f "$SRC_DIR/$required_file" ]] || fail "Required file not found on branch '$REPO_BRANCH': $required_file"
}

install_via_deb() {
  local arch deb_path
  arch="$(dpkg --print-architecture)"


  say "Building .deb package..."
  bash "$SRC_DIR/packaging/build-deb.sh"

  deb_path="$(ls -t "$SRC_DIR"/dist/parallax-host_*_"$arch".deb 2>/dev/null | head -n 1 || true)"
  [[ -n "$deb_path" ]] || fail ".deb package not found in $SRC_DIR/dist"

  say "Installing package: $deb_path"
  $SUDO apt install -y "$deb_path"
}

# User installs take precedence over the package in both systemd and PATH.
# Only remove files recognizable as artifacts of the old Parallax installer.
check_legacy_user_install() {
  local unit="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/prlx-hostd.service"
  local launcher="${XDG_BIN_HOME:-$HOME/.local/bin}/parallax"
  if [[ -e "$unit" ]] && ! { grep -Fq 'Description=Parallax host streaming daemon' "$unit" &&
      { grep -Fq "ExecStart=/bin/sh -lc 'if [ -x" "$unit" || grep -Eq '^ExecStart="?.*/parallax/bin/prlx-hostd"?$' "$unit"; }; }; then
    fail "Custom user service shadows the package: $unit. Move it aside before installing."
  fi
  if [[ -e "$launcher" ]] && ! { grep -Fq 'APP_HOME="${XDG_DATA_HOME:-$HOME/.local/share}/parallax"' "$launcher" &&
      grep -Fq 'exec "$BIN_DIR/prlx-host-ui"' "$launcher"; }; then
    fail "Custom user launcher shadows the package: $launcher. Move it aside before installing."
  fi
}

remove_legacy_user_install() {
  local unit="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/prlx-hostd.service"
  if [[ -e "$unit" ]] && systemctl --user show-environment >/dev/null 2>&1; then
    systemctl --user disable prlx-hostd.service
  fi
  rm -f -- "${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user/prlx-hostd.service" \
    "${XDG_BIN_HOME:-$HOME/.local/bin}/parallax"
}

ensure_rust_for_cargo_mode() {
  if need_cmd cargo && need_cmd rustc; then
    return
  fi
  say "Rust not found. Installing rustup..."
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y
}

load_cargo_env() {
  if [[ -f "$HOME/.cargo/env" ]]; then
    # shellcheck disable=SC1090
    source "$HOME/.cargo/env"
  fi
  need_cmd cargo || fail "cargo not found after Rust installation."
}

install_via_cargo() {
  local app_home local_bin desktop_dir icon_dir
  app_home="${XDG_DATA_HOME:-$HOME/.local/share}/parallax"
  local_bin="${XDG_BIN_HOME:-$HOME/.local/bin}"
  desktop_dir="${XDG_DATA_HOME:-$HOME/.local/share}/applications"
  icon_dir="${XDG_DATA_HOME:-$HOME/.local/share}/icons/hicolor/scalable/apps"


  say "Installing build dependencies (apt) for cargo mode..."
  $SUDO apt-get install -y \
    build-essential pkg-config clang libclang-dev libssl-dev \
    libx11-dev libxext-dev libxfixes-dev libxrender-dev \
    libavcodec-dev libavformat-dev libavutil-dev libswscale-dev \
    desktop-file-utils x11-xserver-utils libgl1 libegl1 libgl1-mesa-dri \
    libxkbcommon0 libxkbcommon-x11-0 libxcursor1 libxi6 libxrandr2 libx11-xcb1 python3

  ensure_rust_for_cargo_mode
  load_cargo_env

  say "Building and installing binaries with cargo..."
  cargo install --locked -j "${CARGO_BUILD_JOBS:-1}" --path "$SRC_DIR/host" --force --root "$app_home/cargo"

  say "Installing launcher and desktop entry for current user..."
  mkdir -p "$app_home/bin" "$local_bin" "$desktop_dir" "$icon_dir"
  install -m 0644 "$SRC_DIR/packaging/usb.py" "$app_home/bin/usb.py"
  install -m 0755 "$app_home/cargo/bin/prlx-hostd" "$app_home/bin/prlx-hostd"
  install -m 0755 "$app_home/cargo/bin/prlx-host-ui" "$app_home/bin/prlx-host-ui"
  install -m 0755 "$SRC_DIR/packaging/templates/parallax-wrapper.sh" "$local_bin/parallax"
  install -m 0644 "$SRC_DIR/packaging/templates/parallax.desktop" "$desktop_dir/parallax.desktop"
  install -m 0644 "$SRC_DIR/packaging/assets/parallax.svg" "$icon_dir/parallax.svg"

  if need_cmd update-desktop-database; then
    update-desktop-database "$desktop_dir" >/dev/null 2>&1 || true
  fi
}

print_result() {
  local cmd_hint
  cmd_hint="parallax"
  say "Installation completed in mode: $MODE"
  printf '\n'
  printf 'Next commands:\n'
  printf '  %s\n' "$cmd_hint"
  printf '  %s host --help\n' "$cmd_hint"
  printf '  %s doctor\n' "$cmd_hint"
  printf '\n'
}

maybe_run_ui() {
  if [[ "$RUN_AFTER_INSTALL" -eq 1 ]]; then
    say "Launching Parallax UI..."
    exec parallax
  fi
}

main() {
  parse_args "$@"
  check_debian_like
  resolve_sudo
  if [[ "$MODE" != cargo && "$EUID" != 0 ]]; then
    check_legacy_user_install
  fi
  # Prefer the published binary on the distribution used to build it.
  source /etc/os-release
  if [[ "$MODE" == deb && "$ID" == debian && "${VERSION_ID:-}" == 13 &&
        "$(dpkg --print-architecture)" == amd64 && ( "$REPO_BRANCH" == v0.3.0 || "$REPO_BRANCH" == v0.2.0 ) &&
        -z "${PARALLAX_REPO_URL:-}" ]]; then
    local stage base file
    stage="$(mktemp -d)"
    trap "rm -rf -- '$stage'" EXIT
    base="https://github.com/wilsonborba/parallax/releases/download/$REPO_BRANCH"
    file="parallax-host_${REPO_BRANCH#v}_amd64.deb"
    curl -fLsS "$base/$file" -o "$stage/$file"
    curl -fLsS "$base/$file.sha256" -o "$stage/$file.sha256"
    (cd "$stage" && sha256sum -c "$file.sha256")
    $SUDO apt-get update
    $SUDO apt-get install -y --no-install-recommends "$stage/$file"
  else
    install_base_apt_deps
    sync_repo
    ensure_repo_layout
    case "$MODE" in
      deb|source) install_via_deb ;;
      cargo) install_via_cargo ;;
    esac
  fi

  if [[ "$MODE" != cargo && "$EUID" != 0 ]]; then
    remove_legacy_user_install
  fi
  if [[ "$MODE" == cargo ]]; then
    local units="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
    mkdir -p "$units"
    sed "s|^ExecStart=.*|ExecStart=\"${XDG_DATA_HOME:-$HOME/.local/share}/parallax/bin/prlx-hostd\"|" \
      "$SRC_DIR/packaging/prlx-hostd.service" > "$units/prlx-hostd.service"
  fi
  if [[ "$EUID" != 0 ]] && systemctl --user show-environment >/dev/null 2>&1; then
    systemctl --user daemon-reload
    systemctl --user enable prlx-hostd.service
    systemctl --user restart prlx-hostd.service
    systemctl --user is-active --quiet prlx-hostd.service || fail "Check journalctl --user -u prlx-hostd"
  else
    say "At desktop login run: systemctl --user enable --now prlx-hostd.service"
  fi
  print_result
  maybe_run_ui
}

if [[ "${BASH_SOURCE[0]:-$0}" == "$0" ]]; then
  main "$@"
fi
