#!/usr/bin/env bash
# CI checks: bundled ffmpeg is universal, depends only on system libs, and encodes like the app does.
# Then (optional, --e2e) opens WAVs with the app itself and expects MP4s + auto-quit.
set -euo pipefail

APP="$1"
MODE="${2:-}"
FF="$APP/Contents/MacOS/ffmpeg"
T="$(mktemp -d)"

lipo -info "$FF"
otool -L "$FF"
# dependency lines are indented; per-arch header lines are not
if otool -L "$FF" | grep -E '^[[:space:]]' | grep -vE '^[[:space:]]*(/usr/lib/|/System/)'; then
  echo "ERROR: ffmpeg links non-system libraries"; exit 1
fi

python3 - "$T" <<'EOF'
import math, os, struct, sys, wave
d = sys.argv[1]
for n, name in [(2, "stereo"), (6, "surround"), (10, "atmos")]:
    w = wave.open(os.path.join(d, name + ".wav"), "wb")
    w.setnchannels(n); w.setsampwidth(2); w.setframerate(48000)
    fr = bytearray()
    for i in range(48000):
        for c in range(n):
            fr += struct.pack("<h", int(8000 * math.sin(2 * math.pi * (220 + 50 * c) * i / 48000)))
    w.writeframes(bytes(fr)); w.close()
EOF

check_mp4() {
  info="$("$FF" -hide_banner -i "$1" 2>&1 || true)"
  echo "$info" | grep -E "Stream #" || true
  [ "$(echo "$info" | grep -c "Stream #")" = "1" ] || { echo "ERROR: expected exactly 1 stream in $1"; exit 1; }
  echo "$info" | grep -q "Audio: aac" || { echo "ERROR: not AAC in $1"; exit 1; }
}

for n in stereo surround; do
  "$FF" -hide_banner -loglevel error -y -i "$T/$n.wav" -map 0:a:0 -c:a aac -b:a 512k -cutoff 20000 \
    -movflags +faststart -f mp4 "$T/$n-cli.mp4"
  check_mp4 "$T/$n-cli.mp4"
done
if arch -x86_64 /usr/bin/true 2>/dev/null; then
  arch -x86_64 "$FF" -hide_banner -version | head -1
fi
echo "ffmpeg CLI check OK"

[ "$MODE" = "--e2e" ] || exit 0

# End-to-end: hand files to the app like a Dock/Finder drop does (Apple Event "open documents").
open -a "$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")" "$T/stereo.wav" "$T/surround.wav"
for _ in $(seq 1 60); do
  [ -f "$T/stereo.mp4" ] && [ -f "$T/surround.mp4" ] && break
  sleep 1
done
ls -la "$T"
check_mp4 "$T/stereo.mp4"
check_mp4 "$T/surround.mp4"

sleep 4
if pgrep -f "IVI MUX.app/Contents/MacOS/IVI MUX" >/dev/null; then
  echo "ERROR: app did not quit after a successful batch"
  pkill -f "IVI MUX.app/Contents/MacOS/IVI MUX" || true
  exit 1
fi
echo "e2e OK: files converted, app quit by itself"
