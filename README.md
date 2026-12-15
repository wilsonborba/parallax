# Parallax

Parallax is an experimental remote-rendering pipeline for streaming a Linux desktop into a
client device (with a focus on VR/AR use cases). It captures an X11 display, encodes it as
H.264, transmits it over UDP, and coordinates sessions over a lightweight TCP control
channel.

## Why Parallax

- **Low-latency streaming:** UDP transport with a minimal framing protocol for fast reassembly.
- **Secure pairing:** Fingerprint-pinned TLS control and authenticated encrypted video.
- **Cross-device clients:** Current client work targets Android, with QR-based pairing.

## Architecture overview

```
+------------------+        TCP control        +-------------------+
| Linux host (Rust)| <-----------------------> | Android client     |
| prlx-hostd       |                           | Parallax Receiver  |
| - X11 capture    |        UDP video          | - H.264 decoder    |
| - H.264 encode   | ========================> | - Stream UI        |
+------------------+                           +-------------------+
```

- **Host daemon (`prlx-hostd`)**: Captures the X11 display, encodes frames, and serves the
  control channel that brokers client sessions.
- **Host UI (`prlx-host-ui`)**: A desktop UI to visualize status and show the pairing QR code.
- **Android client**: Scans the QR code, connects to the control channel, and receives the
  H.264 stream.

## Repository layout

- `host/`: Rust-based host daemon and desktop UI.
- `client/`: Android client (Kotlin + Jetpack Compose).
- `proto/`: UDP packet format and wire protocol documentation.
- `packaging/`: Systemd service unit(s) for the host daemon.

## Install the host

### Download or install

Open [Downloads](https://parallax.asodya.com/v1/download) for the Android/Quest APK, Debian 13 host package, and experimental macOS host archives.

On Debian, Ubuntu, or macOS, run this command as your desktop user:

```bash
curl -fsSL https://parallax.asodya.com/install.sh | bash
```

On Debian 13 amd64 the installer verifies the package checksum and installs it with apt.
Other supported Debian-based systems build the tagged source with one Cargo job.
The installer enables the daemon in the current user session. Open **Parallax Host** to see the pairing PIN.
For a manual Debian package installation, run `systemctl --user enable --now prlx-hostd.service` after apt finishes.

Pass `--mode source` to build the package locally, or `--mode cargo` for a user-local installation.

### Wired Quest connection

1. On Linux or macOS, install [Android SDK Platform-Tools](https://developer.android.com/tools/releases/platform-tools) (`adb`) and open Parallax Host. macOS also requires Python 3; USB support there is experimental.
2. Enable developer mode and USB debugging on the headset. Connect a USB data cable and authorize the host.
3. Run `parallax usb` on the host. Keep the command open during the session.
4. In the receiver's connection settings, select **Use USB cable**, scan the host QR or enter `PIN/fingerprint` using the 16-character fingerprint displayed on the host, and start the stream.
5. To return to Wi-Fi, stop the stream, exit the cable command with Ctrl+C, and scan the host QR code.

Control uses a reverse TCP tunnel. Each monitor has its own loopback video relay.
For a second window, select **Add monitor** in the receiver. The Linux X11 driver must support RandR monitors
and a framebuffer wide enough for the additional desktop. Use **Open monitor window** to reopen a running monitor.

### Experimental macOS host

The same installer works on Apple Silicon and Intel Macs:

```bash
curl -fsSL https://parallax.asodya.com/install.sh | bash
```

It selects the matching release archive, verifies its SHA-256 checksum, and installs the
host UI and daemon under `~/Library/Application Support/Parallax`, adds **Parallax Host**
to `~/Applications` for Finder, and installs a launcher at `~/.local/bin/parallax`. Add `~/.local/bin` to your shell `PATH`, or run the launcher by
its full path. Re-running the command updates the user-local installation.

```bash
parallax                 # open the host UI
parallax host --help     # daemon options
parallax usb             # USB cable bridge (requires adb and Python 3)
parallax doctor          # verify binaries and runtime dependencies
parallax version         # installed release metadata
```

Apple Silicon requires [Homebrew](https://brew.sh/) at `/opt/homebrew` with `ffmpeg@7`
and `openssl@3`. If FFmpeg 7 is missing, the installer uses the existing Homebrew to
install it; if Homebrew or OpenSSL is missing, it explains how to install the prerequisite.
The Intel archive includes its own FFmpeg/x264 runtime and does not require Homebrew or
MacPorts. It includes GPL license notices; the corresponding sources and build recipe
are provided in the release's `parallax-macos-intel-sources.tar.gz` archive. The installer
does not install a package manager.

Grant **Screen Recording** permission in macOS System Settings to Terminal or the
process launching the host. The macOS backend captures each selected active physical display at 1280×720;
extended displays are distinct, while mirrored displays share a source. Virtual monitor
creation remains a separate Linux/X11 feature. The macOS preview is experimental and is
not Developer ID signed or notarized. Physical capture must still be validated on the
specific Mac.

For a source build, use FFmpeg 7 and OpenSSL 3 development libraries and pkg-config,
or the Intel release's source archive and build recipe. The locked Rust bindings do not
support FFmpeg 9.

## Build a `.deb` package (Debian)

From the repo root:

```bash
./packaging/build-deb.sh
```

This creates a package in `dist/`, for example:

```bash
dist/parallax-host_0.3.0_amd64.deb
```

Install it with:

```bash
sudo apt install ./dist/parallax-host_0.3.0_amd64.deb
```

If dependencies are already installed, you can skip `apt` in the build step:

```bash
./packaging/build-deb.sh --skip-deps
```

To run package quality checks with `lintian` after building:

```bash
./packaging/build-deb.sh --lint
```

After install:

- `parallax` is available in `/usr/bin/parallax`.
- The launcher appears in the desktop app menu as **Parallax Host**.
- UI start/stop controls manage the host daemon lifecycle.

## Quick start

### 1) Build the host daemon

From the repo root:

```bash
cd host
cargo build --release
```

Run the daemon (defaults shown in `--help`):

```bash
./target/release/prlx-hostd \
  --display :0 \
  --bind 0.0.0.0:5000 \
  --target 127.0.0.1:5000 \
  --control-bind 0.0.0.0:0
```

The control bind defaults to `0.0.0.0:0`, which lets the OS select an available port. The
selected port is printed by the host UI and included in the pairing QR code.

### 2) Launch the host UI (optional but recommended)

The UI will attempt to connect to the running daemon and show a pairing QR code.

```bash
cd host
cargo run --release --bin prlx-host-ui
```

### 3) Build and run the Android client

Open `client/` in Android Studio **or** build from the command line:

```bash
cd client
./gradlew :app:assembleDebug
```

Install the APK on a device running Android 10+ (minSdk 29). Open the app and scan the QR
code from the host UI to connect.

## Host configuration

`prlx-hostd` accepts CLI flags (run `--help` for the full list):

- `--display <DISPLAY>`: X11 display to capture (default `:0`).
- `--bind <ADDR>`: UDP bind address for the host (default `0.0.0.0:5000`).
- `--target <ADDR>`: UDP target address for the client (default `127.0.0.1:5000`).
- `--control-bind <ADDR>`: TCP control bind address (default `0.0.0.0:0`).
- `--pairing-token <KEY>`: Token required for control sessions (default `auto`).
- `--prefer-hardware` / `--software`: Prefer a supported hardware H.264 encoder or force libx264. Hardware initialization falls back to libx264 if unavailable; the chosen encoder appears in host logs. On Linux, NVENC is supported; on macOS, VideoToolbox is attempted. The older `--prefer-vaapi` option remains an alias, but VAAPI hardware-frame encoding is not implemented.

## Systemd user unit

The Debian package installs a systemd user unit. Run it in the desktop session:

```bash
systemctl --user daemon-reload
systemctl --user enable --now prlx-hostd.service
```

Check status/logs:

```bash
systemctl --user status prlx-hostd.service
journalctl --user -u prlx-hostd.service
```

## Protocol documentation

- UDP packet framing: [`proto/README.md`](proto/README.md)
- TCP control channel: [`proto/CONTROL.md`](proto/CONTROL.md)

## Development notes

- The host currently targets Linux with X11 capture and FFmpeg-based H.264 encoding.
- The Android client uses Jetpack Compose and includes QR-based pairing for ease of setup.

## License

This project is licensed under the terms of the MIT license. See [`LICENSE`](LICENSE).

### Secure transport compatibility

Update the host and headset together: older plaintext versions and old QR codes cannot connect to the secure protocol. Scan the current host QR, or enter the displayed PIN and 16-character certificate fingerprint as `PIN/fingerprint` for manual and USB connections. Verify the fingerprint directly on the host. A daemon restart creates a new identity, so scan or enter the new fingerprint again.


Website releases are built with a single deployment timestamp shared by the footer
and `version.json` (the version and build number come from `page/pubspec.yaml`):

```sh
export PARALLAX_DEPLOYED_AT="$(TZ=Asia/Bangkok date +%Y-%m-%dT%H:%M:%S%:z)"
python3 page/scripts/build_release.py
```

Use the same `PARALLAX_DEPLOYED_AT` for Android and host release builds. Android
release builds require this value; development builds display “Development”.
