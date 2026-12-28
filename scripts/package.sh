#!/bin/bash
# 編譯並做成可以放上 GitHub Releases 的下載包（不會動到「應用程式」裡已安裝的版本）。
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Audio Recording Assistant.app"
./scripts/build.sh --no-install
codesign --verify --strict "$APP"

VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
ZIP="AudioRecordingAssistant-$VERSION.zip"
mkdir -p dist
rm -f "dist/$ZIP" "dist/$ZIP.sha256"
ditto -c -k --norsrc --keepParent "$APP" "dist/$ZIP"
(cd dist && shasum -a 256 "$ZIP" | tee "$ZIP.sha256")
echo "完成：dist/$ZIP"
