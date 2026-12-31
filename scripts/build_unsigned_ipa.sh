#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$PROJECT_DIR/FocusSteady.xcodeproj"
SCHEME="FocusSteady"
ARCHIVE="$PROJECT_DIR/build/FocusSteady.xcarchive"
IPA_DIR="$PROJECT_DIR/build/ipa"
PAYLOAD_DIR="$IPA_DIR/Payload"
IPA_PATH="$IPA_DIR/${SCHEME}-unsigned.ipa"
LOG="$PROJECT_DIR/build/xcodebuild.log"

rm -rf "$PROJECT_DIR/build"
mkdir -p "$PAYLOAD_DIR"

echo "== 使用的 Xcode =="
xcodebuild -version
xcode-select -p

echo "== 归档（未签名）=="
xcodebuild \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -sdk iphoneos \
  -archivePath "$ARCHIVE" \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM="" \
  PROVISIONING_PROFILE_SPECIFIER="" \
  archive 2>&1 | tee "$LOG"

APP_PATH="$(find "$ARCHIVE/Products/Applications" -maxdepth 1 -name '*.app' | head -n 1)"
if [ -z "$APP_PATH" ]; then
  echo "ERROR: 归档里没有找到 .app" >&2
  ls -la "$ARCHIVE/Products" 2>/dev/null || true
  exit 1
fi

echo "== 打包 IPA =="
cp -R "$APP_PATH" "$PAYLOAD_DIR/"
(cd "$IPA_DIR" && zip -r -q "$IPA_PATH" Payload)
rm -rf "$PAYLOAD_DIR"

echo "未签名 IPA: $IPA_PATH"
echo "归档: $ARCHIVE"
ls -lh "$IPA_PATH"
