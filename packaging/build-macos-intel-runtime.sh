#!/usr/bin/env bash
# Build the exact FFmpeg/x264 release runtime on a compatible Intel Mac.
set -euo pipefail
[[ "$(uname -s)" == Darwin && "$(uname -m)" == x86_64 ]] || {
  echo 'An Intel macOS host is required.' >&2; exit 1;
}
: "${PARALLAX_INTEL_BUILD_DIR:?Set PARALLAX_INTEL_BUILD_DIR to a dedicated build directory}"
work="$PARALLAX_INTEL_BUILD_DIR"
case "$work" in /*) ;; *) echo 'Build directory must be absolute.' >&2; exit 1 ;; esac
[[ "$work" != / && "$work" != "$HOME" ]] || { echo 'Unsafe build directory.' >&2; exit 1; }
prefix="$work/prefix"
sources="$work/sources"
mkdir -p "$sources" "$prefix"
ffmpeg=ffmpeg-7.1.6.tar.xz
x264=x264-b35605ace3ddf7c1a5d67a2eb553f034aef41d55.tar.bz2
curl --proto '=https' --tlsv1.2 -fLsS "https://ffmpeg.org/releases/$ffmpeg" -o "$sources/$ffmpeg"
curl --proto '=https' --tlsv1.2 -fLsS "https://code.videolan.org/videolan/x264/-/archive/b35605ace3ddf7c1a5d67a2eb553f034aef41d55/$x264" -o "$sources/$x264"
(cd "$sources" && printf '%s  %s\n' \
  d1406dea139dba8b99409d78222272fe25fe30cc5dad7e11c70874f45e4ed17f "$ffmpeg" \
  6eeb82934e69fd51e043bd8c5b0d152839638d1ce7aa4eea65a3fedcf83ff224 "$x264" | shasum -a 256 -c -)
tar -xjf "$sources/$x264" -C "$work"
tar -xJf "$sources/$ffmpeg" -C "$work"
export PKG_CONFIG_PATH="$prefix/lib/pkgconfig"
(
  cd "$work/x264-b35605ace3ddf7c1a5d67a2eb553f034aef41d55"
  LDFLAGS="-Wl,-headerpad_max_install_names" ./configure --prefix="$prefix" --enable-shared --enable-pic --disable-cli --disable-opencl
  make -j2
  make install
)
(
  cd "$work/ffmpeg-7.1.6"
  ./configure --prefix="$prefix" --install-name-dir='@rpath' \
    --extra-ldflags="-Wl,-headerpad_max_install_names" \
    --enable-shared --disable-static --disable-autodetect --disable-everything \
    --enable-gpl --enable-version3 --enable-libx264 --enable-avfoundation --enable-videotoolbox \
    --enable-indev=avfoundation --enable-encoder=libx264,h264_videotoolbox,rawvideo \
    --enable-decoder=rawvideo --enable-demuxer=rawvideo --enable-muxer=rawvideo,h264 \
    --enable-parser=h264 --enable-protocol=pipe --enable-filter=scale,pad,format,null,anull \
    --disable-ffplay --disable-ffprobe --disable-doc --disable-postproc
  make -j2
  make install
)
# Source bundle contains the exact upstream source bytes, recipe and product source.
cp "$0" "$sources/build-macos-intel-runtime.sh"
cp "$work/ffmpeg-7.1.6/COPYING.GPLv3" "$sources/FFmpeg-COPYING.GPLv3"
cp "$work/x264-b35605ace3ddf7c1a5d67a2eb553f034aef41d55/COPYING" "$sources/x264-COPYING"
cat > "$sources/README.txt" <<'NOTICE'
The Intel Parallax runtime includes FFmpeg 7.1.6 built with GPLv3 and x264
b35605ace3ddf7c1a5d67a2eb553f034aef41d55 (GPL-2.0-or-later). The enclosed
unmodified upstream archives, exact build recipe and Parallax source correspond
to the distributed binaries. The libraries are shared and relocatable.
Sources: https://ffmpeg.org/releases/ffmpeg-7.1.6.tar.xz
https://code.videolan.org/videolan/x264/-/archive/b35605ace3ddf7c1a5d67a2eb553f034aef41d55/x264-b35605ace3ddf7c1a5d67a2eb553f034aef41d55.tar.bz2
NOTICE
