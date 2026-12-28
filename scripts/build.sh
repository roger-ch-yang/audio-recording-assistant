#!/bin/bash
# 編譯、打包成 .app、簽章，並安裝到「應用程式」資料夾。
# 用法：./scripts/build.sh          編譯並安裝
#       ./scripts/build.sh --no-install   只編譯到 build/
set -euo pipefail
cd "$(dirname "$0")/.."

APP_NAME="Audio Recording Assistant"
EXE="AudioRecordingAssistant"
BUILD="build"
APP="$BUILD/$APP_NAME.app"
SIGN_NAME="Audio Recording Assistant Local Signing"
KC="$HOME/Library/Keychains/audio-recording-assistant-signing.keychain-db"
PASS_FILE="$HOME/Library/Application Support/Audio Recording Assistant/signing-password"

./scripts/setup-signing.sh >/dev/null

echo "▸ 編譯"
swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/$EXE"

echo "▸ 產生圖示"
rm -rf "$BUILD/icon" && mkdir -p "$BUILD/icon"
cp scripts/make-icon.swift "$BUILD/icon/main.swift"   # 多檔編譯時，頂層程式碼只能放在 main.swift
swiftc -O -o "$BUILD/icon/make-icon" "$BUILD/icon/main.swift" Sources/AudioRecordingAssistant/IconArt.swift
"$BUILD/icon/make-icon" "$BUILD/icon/AppIcon.iconset"
iconutil -c icns -o "$BUILD/icon/AppIcon.icns" "$BUILD/icon/AppIcon.iconset"

echo "▸ 打包"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$EXE"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp "$BUILD/icon/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

echo "▸ 簽章"
security unlock-keychain -p "$(cat "$PASS_FILE")" "$KC"
codesign --force --options runtime --keychain "$KC" --sign "$SIGN_NAME" \
  --entitlements Resources/entitlements.plist "$APP"

if [ "${1:-}" != "--no-install" ]; then
  echo "▸ 安裝到 /Applications"
  # 正在執行的舊版先結束（錄音中會先自動存檔）
  if pgrep -x "$EXE" >/dev/null; then
    osascript -e "tell application id \"local.audio-recording-assistant\" to quit" || true
    for _ in $(seq 1 50); do pgrep -x "$EXE" >/dev/null || break; sleep 0.2; done
  fi
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" "/Applications/$APP_NAME.app"
  echo "完成：/Applications/$APP_NAME.app"
else
  echo "完成：$APP"
fi
