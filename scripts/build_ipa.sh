#!/bin/bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$PROJECT_DIR/build"
DERIVED_DATA="$BUILD_DIR/DerivedData"
PAYLOAD_DIR="$BUILD_DIR/Payload"
IPA_PATH="$BUILD_DIR/CanonDrop.ipa"

cd "$PROJECT_DIR"

echo "==> 1/3 Gerando CanonDrop.xcodeproj via xcodegen..."
xcodegen generate

echo "==> 2/3 Compilando CanonDrop (iOS Release arm64, sem assinatura para Sideloadly)..."
rm -rf "$PAYLOAD_DIR" "$IPA_PATH"
mkdir -p "$BUILD_DIR"

xcodebuild \
  -project "$PROJECT_DIR/CanonDrop.xcodeproj" \
  -scheme CanonDrop \
  -configuration Release \
  -sdk iphoneos \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$DERIVED_DATA" \
  ARCHS=arm64 \
  ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  AD_HOC_CODE_SIGNING_ALLOWED=YES \
  clean build

APP_PATH="$DERIVED_DATA/Build/Products/Release-iphoneos/CanonDrop.app"
if [ ! -d "$APP_PATH" ]; then
  echo "ERRO: CanonDrop.app não encontrado em $APP_PATH"
  exit 1
fi

echo "==> 3/3 Empacotando IPA para Sideloadly..."
mkdir -p "$PAYLOAD_DIR"
cp -R "$APP_PATH" "$PAYLOAD_DIR/"
(cd "$BUILD_DIR" && zip -qry "$IPA_PATH" Payload)
rm -rf "$PAYLOAD_DIR"

echo ""
echo "SUCESSO! IPA pronto para Sideloadly:"
echo "  $IPA_PATH"
ls -lh "$IPA_PATH"
