#!/usr/bin/env bash
# Builds a minimal static ffmpeg.exe for IVI MUX:
# reads WAV/W64/AIFF/FLAC, encodes AAC, writes MP4. Nothing else.
#
# Run inside an MSYS2 MINGW64 shell (packages: mingw-w64-x86_64-gcc make nasm diffutils pkgconf):
#   tools/build-ffmpeg.sh /path/to/ffmpeg-X.Y.tar.xz /path/to/output-dir
set -euo pipefail

SRC_TARBALL="${1:?ffmpeg source tarball}"
OUT_DIR="${2:?output dir}"
mkdir -p "$OUT_DIR"; OUT_DIR="$(cd "$OUT_DIR" && pwd)"
WORK="$(mktemp -d)"
HERE="$(cd "$(dirname "$0")" && pwd)"

tar -xf "$SRC_TARBALL" -C "$WORK"
cd "$WORK"/ffmpeg-*
perl "$HERE/aac-cbr.pl" "$PWD"

./configure \
  --target-os=mingw32 --arch=x86_64 \
  --disable-everything --disable-autodetect \
  --disable-doc --disable-debug --disable-network \
  --disable-ffplay --disable-ffprobe \
  --disable-avdevice --disable-swscale \
  --enable-protocol=file,pipe \
  --enable-demuxer=wav,w64,aiff,flac \
  --enable-decoder='pcm_*',flac \
  --enable-parser=flac \
  --enable-encoder=aac \
  --enable-muxer=mp4 \
  --enable-filter=aresample,aformat,anull,channelmap,atrim \
  --extra-ldflags=-static \
  --pkg-config-flags=--static

make -j"$(nproc)"
strip ffmpeg.exe

mkdir -p "$OUT_DIR"
cp ffmpeg.exe "$OUT_DIR/ffmpeg.exe"
cp LICENSE.md COPYING.LGPLv2.1 "$OUT_DIR/" 2>/dev/null || true
./ffmpeg.exe -hide_banner -version > "$OUT_DIR/ffmpeg-version.txt"

rm -rf "$WORK"
echo "OK: $OUT_DIR/ffmpeg.exe"
