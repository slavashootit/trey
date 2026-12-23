#!/bin/zsh
# Build «Трей.app», check it, replace the installed one and start it.
# TREY_OUT=<dir> only builds there: the installed app and the running one stay as they are.
set -e
cd "${0:A:h}"
B=build
OUT="${TREY_OUT:-/Applications}"
NEW="$B/Трей.app"
rm -rf "$B"
mkdir -p "$B/icon.iconset" "$NEW/Contents/MacOS" "$NEW/Contents/Resources"
swiftc -O -parse-as-library -swift-version 5 -target arm64-apple-macosx14.0 -o "$B/Trey" Sources/*.swift
clang -Os -Wall -mmacosx-version-min=14.0 -o "$B/dock-guard" Guard/dock-guard.c
"$B/Trey" --selftest
"$B/Trey" --icon "$B/icon.png"
for s in 16 32 128 256 512; do
  sips -z $s $s "$B/icon.png" --out "$B/icon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$B/icon.png" --out "$B/icon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$B/icon.iconset" -o "$NEW/Contents/Resources/AppIcon.icns"
cp "$B/Trey" "$B/dock-guard" "$NEW/Contents/MacOS/"
cat > "$NEW/Contents/Info.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Трей</string>
  <key>CFBundleDisplayName</key><string>Трей</string>
  <key>CFBundleIdentifier</key><string>ua.slava.trey</string>
  <key>CFBundleExecutable</key><string>Trey</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>uk</string><string>en</string></array>
  <key>CFBundleAllowMixedLocalizations</key><true/>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.0.1</string>
  <key>CFBundleVersion</key><string>22</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>NSAppleEventsUsageDescription</key><string>Tray asks Finder whether the Trash is full, and empties it for you.</string>
</dict></plist>
PL
SIGN_ID="-"
security find-identity -v -p codesigning 2>/dev/null | grep -q '"Kadr Dev"' && SIGN_ID="Kadr Dev"
codesign --force --identifier "ua.slava.trey.dock-guard" --sign "$SIGN_ID" "$NEW/Contents/MacOS/dock-guard"
codesign --force --identifier "ua.slava.trey" --sign "$SIGN_ID" "$NEW"
codesign --verify --strict "$NEW"

APP="$OUT/Трей.app"
if [[ "$OUT" == "/Applications" ]]; then
  # Ask it to quit: it puts the system Dock and the windows back first.
  pkill -TERM -x Trey 2>/dev/null || true
  for i in {1..50}; do pgrep -xq Trey || break; sleep 0.1; done
  pgrep -xq Trey && { echo "Трей не завершився за 5 с. Закрий його з меню («Вийти») і запусти збірку ще раз." >&2; exit 1; }
fi
rm -rf "$APP"
ditto "$NEW" "$APP"
[[ "$OUT" == "/Applications" ]] && open -g "$APP"
echo "OK → $APP"
