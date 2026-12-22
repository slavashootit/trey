#!/bin/zsh
# Packs Trey.dmg and Trey.zip into dist/ (the same build.sh). Does not touch /Applications or the running app.
set -e
cd "${0:A:h}/.."
rm -rf dist; mkdir -p dist/stage
TREY_OUT="$PWD/dist/stage" ./build.sh
APP="dist/stage/Трей.app"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
# The in-app updater installs only releases signed with the certificate listed in Sources/App.swift.
HASH=$(grep -oE '"[0-9a-f]{40}"' Sources/App.swift | tr -d '"' | head -1)
codesign --verify --deep --strict -R="identifier \"ua.slava.trey\" and certificate leaf = H\"$HASH\"" "$APP" || {
  echo "ПОМИЛКА: реліз підписано не тим сертифікатом, оновлювач його не встановить. Збери на Маку, де є «Kadr Dev»." >&2; exit 1; }
mkdir dist/dmg && ditto "$APP" "dist/dmg/Трей.app" && ln -s /Applications dist/dmg/Applications
hdiutil create -quiet -volname "Трей $VERSION" -srcfolder dist/dmg -ov -format UDZO dist/Trey.dmg
ditto -c -k --keepParent "$APP" dist/Trey.zip
rm -rf dist/stage dist/dmg
echo "OK: dist/Trey.dmg + dist/Trey.zip (version $VERSION)"
