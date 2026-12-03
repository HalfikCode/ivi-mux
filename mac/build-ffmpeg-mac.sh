#!/usr/bin/env bash
# Builds a minimal universal (arm64 + x86_64) ffmpeg for the macOS app.
# Shared by IVI MUX (AAC -> MP4) and AC3 Converter (raw AC3): WAV/W64/AIFF/FLAC in, AAC + AC3 encoders, MP4 + AC3 muxers.
# Usage: mac/build-ffmpeg-mac.sh <ffmpeg-version> <out-dir>
set -euo pipefail

VER="$1"
OUT="$2"
WORK="$(mktemp -d)"
MINOS="11.0"
ROOT="$(cd "$(dirname "$0")" && pwd)"

curl -fsSL "https://ffmpeg.org/releases/ffmpeg-$VER.tar.xz" -o "$WORK/src.tar.xz"

COMMON=(
  --disable-everything --disable-autodetect
  --disable-doc --disable-debug --disable-network
  --disable-ffplay --disable-ffprobe
  --disable-avdevice --disable-swscale
  --enable-protocol=file,pipe
  --enable-demuxer=wav,w64,aiff,flac
  "--enable-decoder=pcm_*,flac"
  --enable-parser=flac
  --enable-encoder=aac,ac3
  --enable-muxer=mp4,ac3
  --enable-filter=aresample,aformat,anull,channelmap,atrim
)

for arch in arm64 x86_64; do
  mkdir -p "$WORK/$arch"
  tar -xf "$WORK/src.tar.xz" -C "$WORK/$arch" --strip-components=1
  X86ASM=""
  if [ "$arch" = "x86_64" ]; then X86ASM="--disable-x86asm"; fi
  (
    cd "$WORK/$arch"
    perl "$ROOT/../tools/aac-cbr.pl" "$PWD"
    ./configure --cc=clang --arch="$arch" --target-os=darwin --enable-cross-compile \
      --extra-cflags="-arch $arch -mmacosx-version-min=$MINOS" \
      --extra-ldflags="-arch $arch -mmacosx-version-min=$MINOS" \
      "${COMMON[@]}" $X86ASM
    make -j"$(sysctl -n hw.ncpu)" ffmpeg
  )
done

mkdir -p "$OUT"
lipo -create "$WORK/arm64/ffmpeg" "$WORK/x86_64/ffmpeg" -output "$OUT/ffmpeg"
chmod +x "$OUT/ffmpeg"
cp "$WORK/arm64/LICENSE.md" "$WORK/arm64/COPYING.LGPLv2.1" "$OUT/" || true
lipo -info "$OUT/ffmpeg"
otool -L "$OUT/ffmpeg"
rm -rf "$WORK"
