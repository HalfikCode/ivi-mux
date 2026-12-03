#!/usr/bin/env bash
# Builds a universal .app with the bundled ffmpeg, ad-hoc signs it and packs a DMG.
# Usage: mac/build-app.sh <path-to-universal-ffmpeg> <out-dir> [app-source-dir]
#   app-source-dir: folder with Sources/, Info.plist, AppIcon.png (default: mac/ = IVI MUX; mac-ac3/ = AC3 Converter)
# The app name comes from CFBundleName in Info.plist; DMG: <out-dir>/<Name-With-Dashes>-macOS.dmg
set -euo pipefail

FFMPEG="$1"
OUT="$2"
SRC="${3:-$(dirname "$0")}"
SRC="$(cd "$SRC" && pwd)"
NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$SRC/Info.plist")"
SAFE="${NAME// /-}"
APP="$OUT/$NAME.app"
mkdir -p "$OUT"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for arch in arm64 x86_64; do
  xcrun swiftc -O -swift-version 5 -target "$arch-apple-macos11.0" \
    "$SRC"/Sources/*.swift -o "$OUT/$SAFE-$arch"
done
lipo -create "$OUT/$SAFE-arm64" "$OUT/$SAFE-x86_64" -output "$APP/Contents/MacOS/$NAME"

cp "$FFMPEG" "$APP/Contents/MacOS/ffmpeg"
chmod +x "$APP/Contents/MacOS/ffmpeg" "$APP/Contents/MacOS/$NAME"
cp "$SRC/Info.plist" "$APP/Contents/Info.plist"

ICONSET="$OUT/$SAFE.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z "$s" "$s" "$SRC/AppIcon.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  sips -z "$d" "$d" "$SRC/AppIcon.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Ad-hoc signature (no Apple Developer account): inner binary first, then the bundle.
codesign --force --sign - "$APP/Contents/MacOS/ffmpeg"
codesign --force --sign - "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"

STAGE="$OUT/dmg-$SAFE"
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "$NAME" -srcfolder "$STAGE" -ov -format UDZO "$OUT/$SAFE-macOS.dmg"
echo "OK: $OUT/$SAFE-macOS.dmg"
