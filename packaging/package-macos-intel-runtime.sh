#!/usr/bin/env bash
# Make the Intel release independent of runner paths; fail on unknown libraries.
set -euo pipefail
stage="${1:?release staging directory required}"
prefix="${PARALLAX_INTEL_BUILD_DIR:?}/prefix"
mkdir -p "$stage/lib" "$stage/LICENSES"
for name in libavcodec.61.dylib libavdevice.61.dylib libavfilter.10.dylib \
  libavformat.61.dylib libavutil.59.dylib libswresample.5.dylib libswscale.8.dylib libx264.165.dylib; do
  [[ -f "$prefix/lib/$name" ]] || { echo "Missing runtime library $name" >&2; exit 1; }
  cp -L "$prefix/lib/$name" "$stage/lib/$name"
done
cp "$prefix/bin/ffmpeg" "$stage/ffmpeg"
cp "$PARALLAX_INTEL_BUILD_DIR/sources/FFmpeg-COPYING.GPLv3" "$stage/LICENSES/FFmpeg-COPYING.GPLv3"
cp "$PARALLAX_INTEL_BUILD_DIR/sources/x264-COPYING" "$stage/LICENSES/x264-COPYING"
cp LICENSES/OpenSSL-APACHE-2.0.txt "$stage/LICENSES/OpenSSL-APACHE-2.0.txt"
version="$(cargo metadata --locked --no-deps --format-version 1 --manifest-path host/Cargo.toml | python3 -c 'import json,sys; print(next(x["version"] for x in json.load(sys.stdin)["packages"] if x["name"] == "host"))')"
cat > "$stage/LICENSES/Intel-runtime-SOURCES.txt" <<NOTICE
Intel binaries bundle FFmpeg (GPLv3), x264 (GPL-2.0-or-later), and OpenSSL
(Apache-2.0). Their exact
source archives, build recipe and Parallax source accompany the binary release:
https://github.com/wilsonborba/parallax/releases/download/v${version}/parallax-macos-intel-sources.tar.gz
NOTICE
for lib in "$stage"/lib/*.dylib; do
  install_name_tool -id "@rpath/${lib##*/}" "$lib"
  install_name_tool -add_rpath '@loader_path' "$lib"
done
for exe in "$stage/prlx-hostd" "$stage/prlx-host-ui" "$stage/ffmpeg"; do
  install_name_tool -add_rpath '@loader_path/../lib' "$exe"
done
for file in "$stage"/lib/*.dylib "$stage/prlx-hostd" "$stage/prlx-host-ui" "$stage/ffmpeg"; do
  while IFS= read -r dependency; do
    case "$dependency" in
      "$prefix"/lib/*) install_name_tool -change "$dependency" "@rpath/${dependency##*/}" "$file" ;;
    esac
  done < <(otool -L "$file" | tail -n +2 | awk '{print $1}')
  codesign --force --sign - "$file"
  codesign --verify "$file"
  while IFS= read -r dependency; do
    case "$dependency" in
      @rpath/*) [[ -f "$stage/lib/${dependency##*/}" ]] || { echo "Missing $dependency" >&2; exit 1; } ;;
      /usr/lib/*|/System/Library/*) ;;
      *) echo "Unexpected dynamic dependency in ${file##*/}: $dependency" >&2; exit 1 ;;
    esac
  done < <(otool -L "$file" | tail -n +2 | awk '{print $1}')
done
# Test the shipped layout without DYLD_LIBRARY_PATH or Homebrew on PATH.
smoke="$RUNNER_TEMP/parallax-intel-smoke"
mkdir -p "$smoke/bin" "$smoke/lib"
cp "$stage/ffmpeg" "$stage/prlx-hostd" "$stage/prlx-host-ui" "$smoke/bin/"
cp "$stage"/lib/*.dylib "$smoke/lib/"
env -u DYLD_LIBRARY_PATH PATH=/usr/bin:/bin "$smoke/bin/ffmpeg" -version
env -u DYLD_LIBRARY_PATH PATH=/usr/bin:/bin "$smoke/bin/ffmpeg" -hide_banner -encoders | grep -F libx264
env -u DYLD_LIBRARY_PATH PATH=/usr/bin:/bin "$smoke/bin/ffmpeg" -hide_banner -devices | grep -F avfoundation
env -u DYLD_LIBRARY_PATH PATH=/usr/bin:/bin "$smoke/bin/prlx-hostd" --help >/dev/null
env -u DYLD_LIBRARY_PATH PATH=/usr/bin:/bin "$smoke/bin/prlx-host-ui" --help >/dev/null
# Exercise the software encoder, packet muxer and BGRA conversion in the shipped runtime.
python3 -c 'import sys; sys.stdout.buffer.write(bytes(16*16*4))' | \
  env -u DYLD_LIBRARY_PATH PATH=/usr/bin:/bin "$smoke/bin/ffmpeg" -nostdin -v error \
    -f rawvideo -pixel_format bgra -video_size 16x16 -framerate 1 -i pipe:0 \
    -c:v libx264 -preset ultrafast -tune zerolatency -f h264 pipe:1 > "$smoke/frame.h264"
test -s "$smoke/frame.h264"
