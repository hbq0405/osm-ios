#!/usr/bin/env bash
set -euo pipefail

# Gets ONNX Runtime for iOS, which runs the photo restoration model, into Packages/OSMPhotoAI/Frameworks.
# Microsoft publishes no Swift package for it; its official NuGet package contains the same xcframework.
# Does nothing when the pinned version is already there.

VERSION="1.32.0"
SHA512="7e3d8ff6ce68dace4cbf0c1d0e2085e1faf05d425e77580b875c1bd22802527a276ebbdfa07326005b5a8fd6ad8186c17e5710b44dc543acc6bffb3be45404b1"
URL="https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime/$VERSION/microsoft.ml.onnxruntime.$VERSION.nupkg"

IOS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET_DIR="$IOS_ROOT/Packages/OSMPhotoAI/Frameworks"
STAMP="$TARGET_DIR/.version"

if [[ -d "$TARGET_DIR/onnxruntime.xcframework" && "$(cat "$STAMP" 2>/dev/null || true)" == "$SHA512" ]]; then
  echo "ONNX Runtime $VERSION 已就绪"
  exit 0
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/osm-onnxruntime.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

echo "==> 下载 ONNX Runtime $VERSION（约 184 MB）"
curl -fL --retry 3 --silent --show-error -o "$WORK_DIR/package.zip" "$URL"
echo "$SHA512  $WORK_DIR/package.zip" | shasum -a 512 -c - >/dev/null || {
  echo "[ERROR] ONNX Runtime 安装包校验失败，已放弃使用" >&2
  exit 1
}

unzip -q "$WORK_DIR/package.zip" runtimes/ios/native/onnxruntime.xcframework.zip -d "$WORK_DIR"
unzip -q "$WORK_DIR/runtimes/ios/native/onnxruntime.xcframework.zip" -d "$WORK_DIR"
mkdir -p "$TARGET_DIR"
rm -rf "$TARGET_DIR/onnxruntime.xcframework"
mv "$WORK_DIR/onnxruntime.xcframework" "$TARGET_DIR/"
echo "$SHA512" > "$STAMP"
echo "ONNX Runtime $VERSION 已就绪"
