#!/bin/zsh
# Build «Трей.app» into /Applications.
set -e
cd "${0:A:h}"
APP="/Applications/Трей.app"
B=build
rm -rf "$B"
mkdir -p "$B"
swiftc -O -parse-as-library -swift-version 5 -o "$B/Trey" Trey.swift \
  -framework AppKit -framework ApplicationServices -framework SwiftUI -framework ServiceManagement -framework UniformTypeIdentifiers
"$B/Trey" --selftest
"$B/Trey" --icon "$B/icon.png"
mkdir "$B/icon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$B/icon.png" --out "$B/icon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$B/icon.png" --out "$B/icon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$B/icon.iconset" -o "$B/AppIcon.icns"
pkill -x Trey 2>/dev/null || true
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$B/Trey" "$APP/Contents/MacOS/"
cp "$B/AppIcon.icns" "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'PL'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Трей</string>
  <key>CFBundleDisplayName</key><string>Трей</string>
  <key>CFBundleIdentifier</key><string>ua.slava.trey</string>
  <key>CFBundleExecutable</key><string>Trey</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
</dict></plist>
PL
SIGN_ID="-"
security find-identity -v -p codesigning 2>/dev/null | grep -q '"Kadr Dev"' && SIGN_ID="Kadr Dev"
codesign --force --identifier "ua.slava.trey" --sign "$SIGN_ID" "$APP"
touch "$APP"
echo "OK → $APP"
