#!/bin/bash
# 打包 Release 版 HopClip.app，校验代码签名并生成 GitHub Releases 所需的 .zip 与 .sha256 校验文件
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

if [[ -n "${DEVELOPER_DIR:-}" ]]; then
  DEV_DIR="$DEVELOPER_DIR"
elif [[ "$(xcode-select -p 2>/dev/null || true)" == *".app/Contents/Developer" ]]; then
  DEV_DIR="$(xcode-select -p)"
else
  DEV_DIR="/Applications/Xcode.app/Contents/Developer"
fi
ARCH="$(uname -m)"
INFO_PLIST="HopClip/App/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$INFO_PLIST")"

DIST_DIR="$ROOT_DIR/.build/dist"
DERIVED_DIR="$ROOT_DIR/.build/xcode-release"
SPM_DIR="$ROOT_DIR/.build/spm"
APP_PATH="$DERIVED_DIR/Build/Products/Release/HopClip.app"
ZIP_NAME="HopClip-v${VERSION}-macOS-${ARCH}.zip"
ZIP_PATH="$DIST_DIR/$ZIP_NAME"
SHA_PATH="${ZIP_PATH}.sha256"

mkdir -p "$DIST_DIR"

echo "==> 构建 Release 版 HopClip v${VERSION} (${ARCH})…"
DEVELOPER_DIR="$DEV_DIR" xcodebuild \
  -project HopClip.xcodeproj \
  -scheme HopClip \
  -configuration Release \
  -destination "platform=macOS,arch=${ARCH}" \
  -derivedDataPath "$DERIVED_DIR" \
  -clonedSourcePackagesDirPath "$SPM_DIR" \
  build

echo "==> 校验代码签名…"
codesign --verify --deep --strict "$APP_PATH"

echo "==> 打包 ${ZIP_NAME}…"
rm -f "$ZIP_PATH" "$SHA_PATH"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP_PATH" "$ZIP_PATH"

echo "==> 生成 SHA-256 校验文件…"
(cd "$DIST_DIR" && shasum -a 256 "$ZIP_NAME" > "${ZIP_NAME}.sha256")

echo "==> 打包完成："
ls -lh "$ZIP_PATH" "$SHA_PATH"
cat "$SHA_PATH"
