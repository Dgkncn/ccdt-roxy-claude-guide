#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

if ! command -v xcodegen >/dev/null 2>&1; then
  brew install xcodegen
fi
if ! command -v ldid >/dev/null 2>&1; then
  brew install ldid
fi

echo "==> 1. Generating Xcode project via XcodeGen..."
xcodegen generate

echo "==> 2. Building Release iOS app (arm64, unsigned for TrollStore / Sideloadly / AltStore)..."
rm -rf build dist
xcodebuild \
  -project CCDTClient.xcodeproj \
  -scheme CCDTClient \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath build \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  AD_HOC_CODE_SIGNING_ALLOWED=YES \
  clean build

APP_PATH="$(find build/Build/Products/Release-iphoneos -maxdepth 1 -name 'CCDTClient.app' | head -n 1)"
if [ -z "$APP_PATH" ] || [ ! -d "$APP_PATH" ]; then
  echo "ERROR: CCDTClient.app not found!" >&2
  exit 1
fi

echo "==> 3. Applying pseudo-signature & Keychain entitlements via ldid..."
ldid -SCCDTClient/entitlements.plist "$APP_PATH/CCDTClient"

echo "==> 4. Packaging Payload -> dist/CCDT-iOS.ipa..."
mkdir -p dist/Payload
cp -R "$APP_PATH" dist/Payload/CCDTClient.app
(
  cd dist
  zip -qry CCDT-iOS.ipa Payload
  rm -rf Payload
  shasum -a 256 CCDT-iOS.ipa > CCDT-iOS.ipa.sha256
)

ls -lh dist/CCDT-iOS.ipa dist/CCDT-iOS.ipa.sha256
echo "✅ Done: dist/CCDT-iOS.ipa"
