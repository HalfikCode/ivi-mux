#!/usr/bin/env bash
# Builds "IVI MUX.app" (universal) with the bundled ffmpeg, ad-hoc signs it and packs a DMG.
# Usage: mac/build-app.sh <path-to-universal-ffmpeg> <out-dir>
set -euo pipefail

FFMPEG="$1"
OUT="$2"
ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$OUT/IVI MUX.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for arch in arm64 x86_64; do
  xcrun swiftc -O -swift-version 5 -target "$arch-apple-macos11.0" \
    "$ROOT"/Sources/*.swift -o "$OUT/IVIMUX-$arch"
done
lipo -create "$OUT/IVIMUX-arm64" "$OUT/IVIMUX-x86_64" -output "$APP/Contents/MacOS/IVI MUX"

cp "$FFMPEG" "$APP/Contents/MacOS/ffmpeg"
chmod +x "$APP/Contents/MacOS/ffmpeg" "$APP/Contents/MacOS/IVI MUX"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"

ICONSET="$OUT/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z "$s" "$s" "$ROOT/AppIcon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z "$d" "$d" "$ROOT/AppIcon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc signature (no Apple Developer account): inner binary first, then the bundle.
codesign --force --sign - "$APP/Contents/MacOS/ffmpeg"
codesign --force --sign - "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

STAGE="$OUT/dmg"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "IVI MUX" -srcfolder "$STAGE" -ov -format UDZO "$OUT/IVI-MUX-macOS.dmg"
echo "OK: $OUT/IVI-MUX-macOS.dmg"
