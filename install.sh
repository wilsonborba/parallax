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
Parallax installer (Debian/Ubuntu and experimental macOS)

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

On macOS, the default mode installs the experimental release for
this user. Apple Silicon requires Homebrew FFmpeg 7 and OpenSSL 3; Intel includes
its runtime. Screen Recording permission is required. For USB, install Android SDK
Platform-Tools (adb) and Python 3.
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

# This test-only URL must be explicitly enabled and can never point off-machine.
mac_release_base() {
  if [[ -n "${PARALLAX_TEST_RELEASE_BASE:-}" ]]; then
    [[ "${PARALLAX_INSTALL_TESTING:-}" == 1 && "$PARALLAX_TEST_RELEASE_BASE" =~ ^http://127[.]0[.]0[.]1:[0-9]+$ ]] ||
      fail "Test release URL requires PARALLAX_INSTALL_TESTING=1 and an IPv4 loopback URL."
    printf '%s\n' "$PARALLAX_TEST_RELEASE_BASE"
  else
    printf '%s\n' "https://github.com/wilsonborba/parallax/releases/download/$REPO_BRANCH"
  fi
}

mac_brew() {
  local expected
  case "$(uname -m)" in arm64) expected=/opt/homebrew ;; x86_64) expected=/usr/local ;; *) fail "Homebrew is required. Install it from https://brew.sh, then run this installer again." ;; esac
  if [[ -x "$expected/bin/brew" ]]; then printf '%s\n' "$expected/bin/brew"
  elif command -v brew >/dev/null 2>&1 && [[ "$(brew --prefix)" == "$expected" ]]; then command -v brew
  else fail "Homebrew is required. Install it from https://brew.sh, then run this installer again."
  fi
}

install_macos() {
  local arch
  arch="$(uname -m)"
  case "$arch" in arm64|x86_64) ;; *) fail "Unsupported macOS architecture: $arch (requires arm64 or x86_64)." ;; esac
  [[ "$MODE" == deb ]] || fail "macOS uses the packaged release; omit --mode."
  need_cmd curl || fail "curl is required."
  need_cmd tar || fail "tar is required."
  need_cmd shasum || fail "shasum is required."
  need_cmd file || fail "file is required."
  need_cmd sips || fail "macOS sips is required to create the application icon."
  need_cmd iconutil || fail "macOS iconutil is required to create the application icon."

  local brew_bin base stage archive checksum expected actual app_home local_bin launcher item app_bundle icons size scale
  local codesign_bin=/usr/bin/codesign
  base="$(mac_release_base)"
  # Only the loopback fixture may substitute the macOS signing executable.
  if [[ "${PARALLAX_INSTALL_TESTING:-}" == 1 && "$base" == http://127.0.0.1:* && -n "${PARALLAX_TEST_CODESIGN:-}" ]]; then
    codesign_bin="$PARALLAX_TEST_CODESIGN"
  fi
  [[ "$codesign_bin" == /* && -x "$codesign_bin" ]] || fail "macOS codesign is required to sign the Finder app."
  if [[ "$arch" == arm64 ]]; then
    brew_bin="$(mac_brew)"
    if ! "$brew_bin" --prefix --installed ffmpeg@7 >/dev/null 2>&1; then
      say "Installing the required Homebrew FFmpeg 7 runtime..."
      "$brew_bin" install ffmpeg@7
    fi
    "$brew_bin" --prefix --installed openssl@3 >/dev/null 2>&1 ||
      fail "Homebrew OpenSSL 3 is required. Run: brew install openssl@3"

  fi
  archive="parallax-macos-experimental-$arch.tar.gz"
  stage="$(mktemp -d "${TMPDIR:-/tmp}/parallax-install.XXXXXXXX")"
  PRLX_TXN_STAGE="$stage"
  trap 'rm -rf -- "$PRLX_TXN_STAGE"' EXIT
  say "Downloading experimental macOS host for $arch..."
  if [[ "$base" == https://* ]]; then
    curl --proto '=https' --tlsv1.2 -fLsS "$base/$archive" -o "$stage/$archive"
    curl --proto '=https' --tlsv1.2 -fLsS "$base/$archive.sha256" -o "$stage/$archive.sha256"
  else
    curl -fLsS "$base/$archive" -o "$stage/$archive"
    curl -fLsS "$base/$archive.sha256" -o "$stage/$archive.sha256"
  fi
  checksum="$(awk 'NR==1 {print $1} END {if (NR != 1) exit 1}' "$stage/$archive.sha256")" || fail "Invalid checksum file."
  [[ "$checksum" =~ ^[[:xdigit:]]{64}$ ]] || fail "Invalid SHA-256 checksum."
  expected="$(printf '%s' "$checksum" | tr '[:upper:]' '[:lower:]')"
  actual="$(shasum -a 256 "$stage/$archive" | awk '{print $1}')"
  [[ "$actual" == "$expected" ]] || fail "Release checksum verification failed."
  say "Release checksum verified."

  # Restrict extraction to the exact release layout. Reject links before install.
  tar -tzf "$stage/$archive" | while IFS= read -r item; do
    case "$item" in
      ./|./prlx-hostd|./prlx-host-ui|./parallax|./parallax-app-launcher|./usb.py|./parallax-logo.png|./ffmpeg|./version.json|./README.md|./LICENSE|./PREVIEW.txt|./dependencies.txt|./LICENSES/|./LICENSES/Ubuntu-Font-Licence-1.0.txt|./LICENSES/NotoSansThai-OFL-1.1.txt|./LICENSES/FFmpeg-COPYING.GPLv3|./LICENSES/x264-COPYING|./LICENSES/OpenSSL-APACHE-2.0.txt|./LICENSES/Intel-runtime-SOURCES.txt|./lib/|./lib/libavcodec.61.dylib|./lib/libavdevice.61.dylib|./lib/libavfilter.10.dylib|./lib/libavformat.61.dylib|./lib/libavutil.59.dylib|./lib/libswresample.5.dylib|./lib/libswscale.8.dylib|./lib/libx264.165.dylib) ;;
      *) fail "Unexpected file in release archive: $item" ;;
    esac
  done
  tar -tvzf "$stage/$archive" | while IFS= read -r item; do
    case "$item" in -*) ;; d*) ;; *) fail "Release archive contains a link or special file." ;; esac
  done
  tar -tzf "$stage/$archive" | awk 'seen[$0]++ {exit 1}' || fail "Release archive contains duplicate entries."
  mkdir "$stage/unpacked"
  tar -xzf "$stage/$archive" -C "$stage/unpacked"
  for item in prlx-hostd prlx-host-ui parallax-app-launcher parallax usb.py parallax-logo.png version.json README.md LICENSE LICENSES/Ubuntu-Font-Licence-1.0.txt LICENSES/NotoSansThai-OFL-1.1.txt; do
    [[ -f "$stage/unpacked/$item" && ! -L "$stage/unpacked/$item" ]] || fail "Release is missing a regular $item file."
  done
  for item in prlx-hostd prlx-host-ui parallax-app-launcher; do
    file "$stage/unpacked/$item" | grep -Eq "Mach-O.*$arch" || fail "Release $item does not match this Mac ($arch)."
  done
  if [[ "$arch" == x86_64 ]]; then
    for item in ffmpeg lib/libavcodec.61.dylib lib/libavdevice.61.dylib lib/libavfilter.10.dylib lib/libavformat.61.dylib lib/libavutil.59.dylib lib/libswresample.5.dylib lib/libswscale.8.dylib lib/libx264.165.dylib LICENSES/FFmpeg-COPYING.GPLv3 LICENSES/x264-COPYING LICENSES/OpenSSL-APACHE-2.0.txt LICENSES/Intel-runtime-SOURCES.txt; do
      [[ -f "$stage/unpacked/$item" && ! -L "$stage/unpacked/$item" ]] || fail "Release is missing a regular $item file."
    done
    file "$stage/unpacked/ffmpeg" | grep -Eq 'Mach-O.*x86_64' || fail "Release FFmpeg does not match this Mac."
  fi
  grep -Fq '# Parallax macOS launcher' "$stage/unpacked/parallax" || fail "Invalid release launcher."
  app_home="$HOME/Library/Application Support/Parallax"
  local_bin="$HOME/.local/bin"
  launcher="$local_bin/parallax"
  if [[ -e "$launcher" || -L "$launcher" ]]; then
    [[ -f "$launcher" && ! -L "$launcher" ]] && grep -Fq '# Parallax macOS launcher' "$launcher" ||
      fail "An existing command at $launcher is not a Parallax macOS launcher; move it aside first."
  fi
  app_bundle="$HOME/Applications/Parallax Host.app"
  if [[ -e "$app_bundle" || -L "$app_bundle" ]]; then
    [[ -d "$app_bundle" && ! -L "$app_bundle" && -f "$app_bundle/Contents/Info.plist" && ! -L "$app_bundle/Contents/Info.plist" ]] &&
      grep -Fq '<string>com.asodya.parallax.host</string>' "$app_bundle/Contents/Info.plist" ||
      fail "An existing application at $app_bundle is not a Parallax Host installation; move it aside first."
  fi
  if [[ -e "$app_home" || -L "$app_home" ]]; then
    [[ -d "$app_home" && ! -L "$app_home" ]] || fail "Existing Parallax home is not a regular directory."
  fi
  # Build everything beside its destination so each final rename stays on the
  # same filesystem. Preserve unknown files and preferences in the existing home.
  mkdir -p "$HOME/Library/Application Support" "$HOME/Applications" "$local_bin"
  local new_home item_path
  PRLX_TXN_RUNTIME_TXN="" PRLX_TXN_APP_TXN="" PRLX_TXN_LAUNCH_TXN="" PRLX_TXN_COMMITTED=0
  PRLX_TXN_RUNTIME_STARTED=0 PRLX_TXN_APP_STARTED=0 PRLX_TXN_LAUNCH_STARTED=0
  PRLX_TXN_HAD_RUNTIME=0 PRLX_TXN_HAD_APP=0 PRLX_TXN_HAD_LAUNCHER=0
  PRLX_TXN_STAGE="$stage" PRLX_TXN_HOME="$app_home" PRLX_TXN_APP="$app_bundle" PRLX_TXN_LAUNCHER="$launcher"
  mac_install_cleanup() {
    local result=$? preserve=0 cleanup_path
    trap - EXIT INT TERM
    set +e
    if [[ "$PRLX_TXN_COMMITTED" != 1 ]]; then
      if [[ "$PRLX_TXN_LAUNCH_STARTED" == 1 ]]; then
        if [[ "$PRLX_TXN_HAD_LAUNCHER" == 1 && -f "$PRLX_TXN_LAUNCH_TXN/previous" ]]; then
          mv -f "$PRLX_TXN_LAUNCH_TXN/previous" "$PRLX_TXN_LAUNCHER" || preserve=1
        elif [[ "$PRLX_TXN_HAD_LAUNCHER" == 0 ]]; then rm -f -- "$PRLX_TXN_LAUNCHER"; fi
      fi
      if [[ "$PRLX_TXN_APP_STARTED" == 1 ]]; then
        if [[ -d "$PRLX_TXN_APP_TXN/previous.app" ]]; then
          [[ ! -e "$PRLX_TXN_APP" ]] || rm -rf -- "$PRLX_TXN_APP"
          mv "$PRLX_TXN_APP_TXN/previous.app" "$PRLX_TXN_APP" || preserve=1
        elif [[ "$PRLX_TXN_HAD_APP" == 0 ]]; then rm -rf -- "$PRLX_TXN_APP"; fi
      fi
      if [[ "$PRLX_TXN_RUNTIME_STARTED" == 1 ]]; then
        if [[ -d "$PRLX_TXN_RUNTIME_TXN/previous" ]]; then
          [[ ! -e "$PRLX_TXN_HOME" ]] || rm -rf -- "$PRLX_TXN_HOME"
          mv "$PRLX_TXN_RUNTIME_TXN/previous" "$PRLX_TXN_HOME" || preserve=1
        elif [[ "$PRLX_TXN_HAD_RUNTIME" == 0 ]]; then rm -rf -- "$PRLX_TXN_HOME"; fi
      fi
    fi
    rm -rf -- "$PRLX_TXN_STAGE"
    if [[ "$preserve" == 0 ]]; then
      for cleanup_path in "$PRLX_TXN_RUNTIME_TXN" "$PRLX_TXN_APP_TXN" "$PRLX_TXN_LAUNCH_TXN"; do
        [[ -z "$cleanup_path" ]] || rm -rf -- "$cleanup_path"
      done
    else printf 'Could not complete rollback; recovery files remain under %s, %s and %s\n' "$PRLX_TXN_RUNTIME_TXN" "$PRLX_TXN_APP_TXN" "$PRLX_TXN_LAUNCH_TXN" >&2; fi
    exit "$result"
  }
  trap mac_install_cleanup EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  PRLX_TXN_RUNTIME_TXN="$(mktemp -d "$HOME/Library/Application Support/.parallax-install.XXXXXXXX")"
  PRLX_TXN_APP_TXN="$(mktemp -d "$HOME/Applications/.parallax-install.XXXXXXXX")"
  PRLX_TXN_LAUNCH_TXN="$(mktemp -d "$local_bin/.parallax-install.XXXXXXXX")"
  new_home="$PRLX_TXN_RUNTIME_TXN/new"
  mkdir "$new_home"
  if [[ -d "$app_home" ]]; then
    PRLX_TXN_HAD_RUNTIME=1
    cp -pRP "$app_home/." "$new_home/"
  fi
  [[ ! -d "$app_bundle" ]] || PRLX_TXN_HAD_APP=1
  if [[ -f "$launcher" ]]; then
    PRLX_TXN_HAD_LAUNCHER=1
    cp -p "$launcher" "$PRLX_TXN_LAUNCH_TXN/previous"
  fi
  for item_path in bin lib LICENSES bin/prlx-hostd bin/prlx-host-ui bin/usb.py bin/ffmpeg version.json README.md LICENSE LICENSES/Ubuntu-Font-Licence-1.0.txt LICENSES/NotoSansThai-OFL-1.1.txt LICENSES/FFmpeg-COPYING.GPLv3 LICENSES/x264-COPYING LICENSES/OpenSSL-APACHE-2.0.txt LICENSES/Intel-runtime-SOURCES.txt lib/libavcodec.61.dylib lib/libavdevice.61.dylib lib/libavfilter.10.dylib lib/libavformat.61.dylib lib/libavutil.59.dylib lib/libswresample.5.dylib lib/libswscale.8.dylib lib/libx264.165.dylib; do
    [[ ! -L "$new_home/$item_path" ]] || fail "Existing Parallax path is a symbolic link: $item_path"
  done
  # Build the Finder entry in staging first. The executable resolves the
  # existing user-local launcher at runtime, including paths containing spaces.
  mkdir -p "$stage/Parallax Host.app/Contents/MacOS" "$stage/Parallax Host.app/Contents/Resources"
  cat > "$stage/Parallax Host.app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.asodya.parallax.host</string>
<key>CFBundleName</key><string>Parallax Host</string>
<key>CFBundleDisplayName</key><string>Parallax Host</string>
<key>CFBundleExecutable</key><string>parallax-host</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
  install -m 0755 "$stage/unpacked/parallax-app-launcher" "$stage/Parallax Host.app/Contents/MacOS/parallax-host"
  icons="$stage/AppIcon.iconset"
  mkdir "$icons"
  for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$stage/unpacked/parallax-logo.png" --out "$icons/icon_${size}x${size}.png" >/dev/null
    scale=$((size * 2))
    sips -z "$scale" "$scale" "$stage/unpacked/parallax-logo.png" --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
  done
  iconutil -c icns "$icons" -o "$stage/Parallax Host.app/Contents/Resources/AppIcon.icns"
  mkdir -p "$new_home/bin" "$new_home/LICENSES"
  install -m 0755 "$stage/unpacked/prlx-hostd" "$new_home/bin/prlx-hostd"
  install -m 0755 "$stage/unpacked/prlx-host-ui" "$new_home/bin/prlx-host-ui"
  install -m 0644 "$stage/unpacked/usb.py" "$new_home/bin/usb.py"
  install -m 0644 "$stage/unpacked/version.json" "$new_home/version.json"
  install -m 0644 "$stage/unpacked/README.md" "$new_home/README.md"
  install -m 0644 "$stage/unpacked/LICENSE" "$new_home/LICENSE"
  install -m 0644 "$stage/unpacked/LICENSES/Ubuntu-Font-Licence-1.0.txt" "$new_home/LICENSES/Ubuntu-Font-Licence-1.0.txt"
  install -m 0644 "$stage/unpacked/LICENSES/NotoSansThai-OFL-1.1.txt" "$new_home/LICENSES/NotoSansThai-OFL-1.1.txt"
  if [[ "$arch" == x86_64 ]]; then
    mkdir -p "$new_home/lib"
    install -m 0755 "$stage/unpacked/ffmpeg" "$new_home/bin/ffmpeg"
    for item in libavcodec.61.dylib libavdevice.61.dylib libavfilter.10.dylib libavformat.61.dylib libavutil.59.dylib libswresample.5.dylib libswscale.8.dylib libx264.165.dylib; do
      install -m 0755 "$stage/unpacked/lib/$item" "$new_home/lib/$item"
    done
    for item in FFmpeg-COPYING.GPLv3 x264-COPYING OpenSSL-APACHE-2.0.txt Intel-runtime-SOURCES.txt; do
      install -m 0644 "$stage/unpacked/LICENSES/$item" "$new_home/LICENSES/$item"
    done
  fi
  install -m 0755 "$stage/unpacked/parallax" "$PRLX_TXN_LAUNCH_TXN/new"
  cp -RP "$stage/Parallax Host.app" "$PRLX_TXN_APP_TXN/new.app"
  # Finder and TCC need a stable signed bundle identity. This is an ad hoc
  # signature; the preview remains unsigned by a Developer ID and unnotarized.
  "$codesign_bin" --force --sign - --timestamp=none "$PRLX_TXN_APP_TXN/new.app"
  "$codesign_bin" --verify --strict "$PRLX_TXN_APP_TXN/new.app"

  PRLX_TXN_RUNTIME_STARTED=1
  if [[ "$PRLX_TXN_HAD_RUNTIME" == 1 ]]; then mv "$app_home" "$PRLX_TXN_RUNTIME_TXN/previous"; fi
  mv "$new_home" "$app_home"
  PRLX_TXN_APP_STARTED=1
  if [[ "$PRLX_TXN_HAD_APP" == 1 ]]; then mv "$app_bundle" "$PRLX_TXN_APP_TXN/previous.app"; fi
  mv "$PRLX_TXN_APP_TXN/new.app" "$app_bundle"
  "$codesign_bin" --verify --strict "$app_bundle"
  PRLX_TXN_LAUNCH_STARTED=1
  mv -f "$PRLX_TXN_LAUNCH_TXN/new" "$launcher"
  PRLX_TXN_COMMITTED=1
  say "Installed experimental macOS host for this user."
  printf '\nOpen Parallax Host from Finder:  %s\n' "$app_bundle"
  printf 'Open the host UI from Terminal: "%s"\n' "$launcher"
  printf 'USB setup:         "%s" usb (requires adb and Python 3)\n' "$launcher"
  printf 'Daemon help:       "%s" host --help\n' "$launcher"
  printf 'Check installation: "%s" doctor\n' "$launcher"
  printf 'Grant Screen Recording permission to Terminal or the process launching Parallax.\n'
  printf 'The preview is not Developer ID signed or notarized.\n'
  case ":$PATH:" in *":$local_bin:"*) ;; *) printf 'Add %s to PATH to run parallax by name.\n' "$local_bin" ;; esac
  rm -rf -- "$stage" "$PRLX_TXN_RUNTIME_TXN" "$PRLX_TXN_APP_TXN" "$PRLX_TXN_LAUNCH_TXN"
  trap - EXIT INT TERM
  if [[ "$RUN_AFTER_INSTALL" -eq 1 ]]; then exec "$launcher"; fi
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
  if [[ "$(uname -s)" == Darwin ]]; then
    install_macos
    return
  fi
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
