#!/bin/bash
# 建立一張只給這台電腦用的程式簽章憑證，放在專用的鑰匙圈裡。
# 用途：讓每次重新編譯的 App 在 macOS 眼中都是「同一個 App」，麥克風與錄音權限不會被重置。
# 用專用鑰匙圈（而不是登入鑰匙圈），是因為密碼由腳本隨機產生並存在本機，簽章時不會跳出密碼視窗。
# 只需要跑一次；憑證已存在時直接結束。
set -euo pipefail

NAME="Audio Recording Assistant Local Signing"
KC="$HOME/Library/Keychains/audio-recording-assistant-signing.keychain-db"
PASS_FILE="$HOME/Library/Application Support/Audio Recording Assistant/signing-password"   # 隨機密碼，只存在本機

if [ -f "$KC" ] && security find-certificate -c "$NAME" "$KC" >/dev/null 2>&1; then
  echo "憑證已存在：$NAME"
  exit 0
fi

if [ ! -s "$PASS_FILE" ]; then
  if [ -f "$KC" ]; then
    echo "找不到鑰匙圈密碼檔：$PASS_FILE" >&2
    exit 1
  fi
  mkdir -p "$(dirname "$PASS_FILE")"
  (umask 077; /usr/bin/openssl rand -hex 24 > "$PASS_FILE")
fi
KC_PASS="$(cat "$PASS_FILE")"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.conf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -config "$TMP/cert.conf" -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
  -name "$NAME" -out "$TMP/id.p12" -passout pass:tmp 2>/dev/null

[ -f "$KC" ] || security create-keychain -p "$KC_PASS" "$KC"
security set-keychain-settings "$KC"            # 不自動上鎖
security unlock-keychain -p "$KC_PASS" "$KC"
security import "$TMP/id.p12" -k "$KC" -P tmp -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" "$KC" >/dev/null

# 加進鑰匙圈搜尋清單，codesign 才找得到
EXISTING=$(security list-keychains -d user | sed 's/[" ]//g')
echo "$EXISTING" | grep -qx "$KC" || security list-keychains -d user -s $EXISTING "$KC"

echo "已建立憑證：$NAME"
