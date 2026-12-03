"""Checks a raw AC3 file: every frame has the sync word, constant bitrate, expected channel count.
Usage: python3 ac3check.py file.ac3 <channels> <kbps>"""
import sys

RATES = [32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 448, 512, 576, 640]
SR = {0: 48000, 1: 44100, 2: 32000}
ACMOD_CH = [2, 1, 2, 3, 3, 4, 4, 5]

path, want_ch, want_kbps = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
d = open(path, "rb").read()


class Bits:
    def __init__(self, b, pos):
        self.b, self.p = b, pos * 8

    def get(self, n):
        v = 0
        for _ in range(n):
            v = (v << 1) | ((self.b[self.p >> 3] >> (7 - (self.p & 7))) & 1)
            self.p += 1
        return v


def frame_info(off):
    assert d[off:off + 2] == b"\x0b\x77", "no AC3 sync word at offset %d" % off
    fscod, frmsizecod = d[off + 4] >> 6, d[off + 4] & 0x3F
    sr = SR[fscod]
    kbps = RATES[frmsizecod >> 1]
    size = kbps * 1000 * 1536 // sr // 8  # bytes per frame
    if sr == 44100:
        size = (kbps * 1000 * 1536 // sr // 8 // 2 + (frmsizecod & 1)) * 2
    b = Bits(d, off + 5)
    b.get(5)  # bsid
    b.get(3)  # bsmod
    acmod = b.get(3)
    if (acmod & 1) and acmod != 1:
        b.get(2)
    if acmod & 4:
        b.get(2)
    if acmod == 2:
        b.get(2)
    lfe = b.get(1)
    return kbps, sr, ACMOD_CH[acmod] + lfe, size


off, frames, rates, chans = 0, 0, set(), set()
while off < len(d):
    kbps, sr, ch, size = frame_info(off)
    rates.add(kbps); chans.add(ch)
    off += size
    frames += 1

assert off == len(d), "trailing garbage / truncated frame"
assert rates == {want_kbps}, "bitrate %s, expected %d" % (sorted(rates), want_kbps)
assert chans == {want_ch}, "channels %s, expected %d" % (sorted(chans), want_ch)
print("ac3 ok: %s  %d frames, %d kbps CBR, %d ch, %d Hz" % (path.split("/")[-1], frames, want_kbps, want_ch, sr))
