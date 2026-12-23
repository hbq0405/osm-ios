#!/usr/bin/env bash
set -euo pipefail

# Builds an unsigned iOS arm64 .ipa (for SideStore / AltStore / TrollStore / Sideloadly).
# Optionally set OSM_IOS_BUILD_ROOT (e.g. an external drive or NAS mount) to store
# SPM caches, archives, and exported .ipa files outside the local Mac SSD.
# If OSM_IOS_DERIVED_DATA is provided by the caller, it is preserved and NEVER deleted.

resolve_abs_path() {
  local raw="$1"
  if [[ "$raw" == /* ]]; then
    printf '%s\n' "$raw"
  else
    printf '%s/%s\n' "$(pwd)" "$raw"
  fi
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
BUILD_ROOT="$(resolve_abs_path "${OSM_IOS_BUILD_ROOT:-$IOS_ROOT/build}")"
SPM_CACHE_DIR="$(resolve_abs_path "${OSM_IOS_SPM_CACHE:-$BUILD_ROOT/spm-cache}")"
SOURCE_PACKAGES_DIR="$(resolve_abs_path "${OSM_IOS_SOURCE_PACKAGES:-$BUILD_ROOT/SourcePackages}")"

OWNED_TEMP_DIRS=()
cleanup() {
  local dir
  for dir in "${OWNED_TEMP_DIRS[@]:-}"; do
    if [[ -n "$dir" && -d "$dir" ]]; then
      rm -rf "$dir"
    fi
  done
}
trap cleanup EXIT

if [[ -n "${OSM_IOS_DERIVED_DATA:-}" ]]; then
  LOCAL_DERIVED="$(resolve_abs_path "$OSM_IOS_DERIVED_DATA")"
  mkdir -p "$LOCAL_DERIVED"
else
  LOCAL_DERIVED="$(mktemp -d "${TMPDIR:-/tmp}/osm-ios-derived.XXXXXX")"
  OWNED_TEMP_DIRS+=("$LOCAL_DERIVED")
fi

# Preserve any caller-specified DEVELOPER_DIR; fall back to default Xcode.app only if unset.
if [[ -z "${DEVELOPER_DIR:-}" && -d "/Applications/Xcode.app/Contents/Developer" ]]; then
  export DEVELOPER_DIR="/Applications/Xcode.app/Contents/Developer"
fi

if ! command -v xcodebuild >/dev/null 2>&1 || ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
  echo "[ERROR] 未检测到完整的 Xcode.app 或 iphoneos SDK。请先安装 Xcode（26.0+ / Swift 6.2+）并安装 iOS 平台组件。" >&2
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

echo "==> 工具链信息：$(xcodebuild -version | tr '\n' ' ') | xcodegen $(xcodegen --version)"

echo "==> [1/4] 生成 Xcode 工程 (project.yml -> OSM.xcodeproj) 并安装锁定依赖"
cd "$IOS_ROOT"
"$SCRIPT_DIR/fetch-onnxruntime.sh"
xcodegen generate

PIN_SOURCE="$IOS_ROOT/Packages/OSMPlayer/Package.resolved"
WORKSPACE_SPM_DIR="$IOS_ROOT/OSM.xcodeproj/project.xcworkspace/xcshareddata/swiftpm"
WORKSPACE_RESOLVED="$WORKSPACE_SPM_DIR/Package.resolved"
if [[ -f "$PIN_SOURCE" ]]; then
  mkdir -p "$WORKSPACE_SPM_DIR"
  cp "$PIN_SOURCE" "$WORKSPACE_RESOLVED"
fi

echo "==> [2/4] 构建 Release Archive (iOS arm64，跳过签名供自签工具重签)"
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

echo "==> [3/4] 校验锁定依赖版本与主二进制架构"
if [[ -f "$PIN_SOURCE" && -f "$WORKSPACE_RESOLVED" ]]; then
  python3 - "$PIN_SOURCE" "$WORKSPACE_RESOLVED" <<'PY'
import json, sys
with open(sys.argv[1]) as f:
    expected = {p["identity"]: (p["state"].get("version"), p["state"].get("revision")) for p in json.load(f).get("pins", [])}
with open(sys.argv[2]) as f:
    actual = {p["identity"]: (p["state"].get("version"), p["state"].get("revision")) for p in json.load(f).get("pins", [])}
mismatches = []
for ident, exp in expected.items():
    act = actual.get(ident)
    if act != exp:
        mismatches.append(f"{ident}: expected {exp}, got {act}")
if mismatches:
    print("[ERROR] SwiftPM 依赖解析版本与 Packages/OSMPlayer/Package.resolved 不一致:", file=sys.stderr)
    for m in mismatches:
        print("  -", m, file=sys.stderr)
    sys.exit(1)
print("SwiftPM 锁定依赖核验通过:", ", ".join(f"{k}@{v[0]}" for k, v in sorted(expected.items())))
PY
fi

APP_BUNDLE="$ARCHIVE_PATH/Products/Applications/OSM.app"
lipo -info "$APP_BUNDLE/OSM" | grep -q "arm64" || {
  echo "[ERROR] 归档主二进制缺少 arm64 架构" >&2
  exit 1
}

echo "==> [4/4] 打包并校验未签名 .ipa: $IPA_OUT"
PAYLOAD_STAGE="$(mktemp -d "${TMPDIR:-/tmp}/osm-ios-payload.XXXXXX")"
OWNED_TEMP_DIRS+=("$PAYLOAD_STAGE")
mkdir -p "$PAYLOAD_STAGE/Payload"
cp -R "$APP_BUNDLE" "$PAYLOAD_STAGE/Payload/"
(cd "$PAYLOAD_STAGE" && zip -qry "$IPA_OUT" Payload)
unzip -tq "$IPA_OUT"

echo "✅ 构建完成：$IPA_OUT"
ls -lh "$IPA_OUT"
