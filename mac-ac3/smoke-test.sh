#!/usr/bin/env bash
# CI checks for AC3 Converter: the bundled ffmpeg encodes raw AC3 at the requested bitrate/channels,
# then (optional, --e2e) the app itself converts WAVs handed to it like a Dock/Finder drop and quits.
# Usage: mac-ac3/smoke-test.sh "<path>/AC3 Converter.app" [--e2e]
set -euo pipefail

APP="$1"
MODE="${2:-}"
FF="$APP/Contents/MacOS/ffmpeg"
HERE="$(cd "$(dirname "$0")" && pwd)"
T="$(mktemp -d)"

python3 - "$T" <<'EOF'
import math, os, struct, sys, wave
d = sys.argv[1]
for n, name in [(2, "stereo"), (6, "surround"), (8, "eight")]:
    w = wave.open(os.path.join(d, name + ".wav"), "wb")
    w.setnchannels(n); w.setsampwidth(2); w.setframerate(48000)
    fr = bytearray()
    for i in range(48000 * 2):
        for c in range(n):
            fr += struct.pack("<h", int(8000 * math.sin(2 * math.pi * (220 + 50 * c) * i / 48000)))
    w.writeframes(bytes(fr)); w.close()
EOF

check() { python3 "$HERE/ac3check.py" "$@"; }

for spec in stereo:2:192 surround:6:448 surround:6:640; do
  IFS=: read -r n ch br <<<"$spec"
  "$FF" -hide_banner -loglevel error -y -i "$T/$n.wav" -map 0:a:0 -c:a ac3 -b:a "${br}k" -f ac3 "$T/$n-$br.ac3"
  check "$T/$n-$br.ac3" "$ch" "$br"
done
echo "ffmpeg AC3 check OK"

[ "$MODE" = "--e2e" ] || exit 0

# End-to-end at the app's saved bitrate (set it explicitly), Apple Event "open documents" like a Dock drop.
defaults write local.ivimux.ac3converter bitrateKbps -int 384
open -a "$(cd "$(dirname "$APP")" && pwd)/$(basename "$APP")" "$T/stereo.wav" "$T/surround.wav"
for _ in $(seq 1 60); do
  [ -f "$T/stereo.ac3" ] && [ -f "$T/surround.ac3" ] && break
  sleep 1
done
ls -la "$T"
check "$T/stereo.ac3" 2 384
check "$T/surround.ac3" 6 384

sleep 4
if pgrep -f "AC3 Converter.app/Contents/MacOS/AC3 Converter" >/dev/null; then
  echo "ERROR: app did not quit after a successful batch"
  pkill -f "AC3 Converter.app/Contents/MacOS/AC3 Converter" || true
  exit 1
fi
echo "e2e OK: files converted, app quit by itself"
