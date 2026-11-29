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

# The bundled ffmpeg has no MP4 demuxer, so inspect the output with Python (box structure) + afinfo (channels).
cat > "$T/mp4check.py" <<'EOF'
import struct, sys
data = open(sys.argv[1], "rb").read()
def boxes(s, e):
    i = s
    while i + 8 <= e:
        size, typ = struct.unpack(">I4s", data[i:i + 8]); hdr = 8
        if size == 1: size = struct.unpack(">Q", data[i + 8:i + 16])[0]; hdr = 16
        elif size == 0: size = e - i
        yield typ.decode("latin1"), i + hdr, i + size
        i += size
def find(path, s, e):
    for t, cs, ce in boxes(s, e):
        if t == path[0]:
            return (cs, ce) if len(path) == 1 else find(path[1:], cs, ce)
    return None
moov = find(["moov"], 0, len(data))
traks = [(s, e) for t, s, e in boxes(*moov) if t == "trak"]
assert len(traks) == 1, "expected exactly 1 track, got %d" % len(traks)
hdlr = find(["mdia", "hdlr"], *traks[0])
handler = data[hdlr[0] + 8:hdlr[0] + 12].decode("latin1")
stsd = find(["mdia", "minf", "stbl", "stsd"], *traks[0])
fmt = data[stsd[0] + 12:stsd[0] + 16].decode("latin1")
assert handler == "soun", "track is not audio: " + handler
assert fmt == "mp4a", "codec is not AAC: " + fmt
print("mp4 ok: 1 track, soun/mp4a")
EOF

check_mp4() {
  python3 "$T/mp4check.py" "$1"
  info="$(afinfo "$1")"
  echo "$info" | grep -E "Data format|bit rate" || true
  echo "$info" | grep -qE "Data format: +$2 ch" || { echo "ERROR: expected $2 channels in $1"; exit 1; }
}

for pair in stereo:2 surround:6; do
  n="${pair%%:*}"; ch="${pair##*:}"
  "$FF" -hide_banner -loglevel error -y -i "$T/$n.wav" -map 0:a:0 -c:a aac -b:a 512k -cutoff 20000 \
    -movflags +faststart -f mp4 "$T/$n-cli.mp4"
  check_mp4 "$T/$n-cli.mp4" "$ch"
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
check_mp4 "$T/stereo.mp4" 2
check_mp4 "$T/surround.mp4" 6

sleep 4
if pgrep -f "IVI MUX.app/Contents/MacOS/IVI MUX" >/dev/null; then
  echo "ERROR: app did not quit after a successful batch"
  pkill -f "IVI MUX.app/Contents/MacOS/IVI MUX" || true
  exit 1
fi
echo "e2e OK: files converted, app quit by itself"
