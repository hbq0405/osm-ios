#!/usr/bin/env bash
set -euo pipefail

# Builds an unsigned iOS arm64 .ipa (for SideStore / AltStore / TrollStore / Sideloadly).
# Optionally set OSM_IOS_BUILD_ROOT (e.g. an external drive or NAS mount) to store
# SPM caches, archives, and exported .ipa files outside the local Mac SSD.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_ROOT="${OSM_IOS_BUILD_ROOT:-$IOS_ROOT/build}"
SPM_CACHE_DIR="${OSM_IOS_SPM_CACHE:-$BUILD_ROOT/spm-cache}"
SOURCE_PACKAGES_DIR="${OSM_IOS_SOURCE_PACKAGES:-$BUILD_ROOT/SourcePackages}"
LOCAL_DERIVED="${OSM_IOS_DERIVED_DATA:-/tmp/osm-ios-derived}"

if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

if ! command -v xcodebuild >/dev/null 2>&1 || ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
  echo "[ERROR] 未检测到完整的 Xcode.app 或 iphoneos SDK。请先安装 Xcode 并安装 iOS 平台组件。" >&2
  exit 1
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "[ERROR] 未检测到 xcodegen，请执行: brew install xcodegen" >&2
  exit 1
fi

mkdir -p "$SPM_CACHE_DIR" "$SOURCE_PACKAGES_DIR" "$BUILD_ROOT/archives" "$BUILD_ROOT/ipa"
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"
ARCHIVE_PATH="$BUILD_ROOT/archives/OSM-$TIMESTAMP.xcarchive"
IPA_OUT="$BUILD_ROOT/ipa/OSM-unsigned-$TIMESTAMP.ipa"

echo "==> [1/3] 生成 Xcode 工程 (project.yml -> OSM.xcodeproj)"
cd "$IOS_ROOT"
xcodegen generate

echo "==> [2/3] 构建 Release Archive (iOS arm64，跳过签名供自签工具重签)"
xcodebuild archive \
  -project "$IOS_ROOT/OSM.xcodeproj" \
  -scheme OSM \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$LOCAL_DERIVED" \
  -packageCachePath "$SPM_CACHE_DIR" \
  -clonedSourcePackagesDirPath "$SOURCE_PACKAGES_DIR" \
  -archivePath "$ARCHIVE_PATH" \
  CODE_SIGN_IDENTITY="" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO

echo "==> [3/3] 打包未签名 .ipa: $IPA_OUT"
PAYLOAD_STAGE="$(mktemp -d)"
trap 'rm -rf "$PAYLOAD_STAGE"' EXIT
mkdir -p "$PAYLOAD_STAGE/Payload"
cp -R "$ARCHIVE_PATH/Products/Applications/OSM.app" "$PAYLOAD_STAGE/Payload/"
(cd "$PAYLOAD_STAGE" && zip -qry "$IPA_OUT" Payload)

echo "==> 清理本地临时 DerivedData"
rm -rf "$LOCAL_DERIVED"

echo "✅ 构建完成：$IPA_OUT"
ls -lh "$IPA_OUT"
