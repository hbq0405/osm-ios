#!/usr/bin/env bash
set -euo pipefail

# Fails unless MARKETING_VERSION in project.yml is newer than every released version (the v* tags on GitHub).
# For a tag build, pass the tag: it must match MARKETING_VERSION and is left out of the released versions.

cd "$(dirname "${BASH_SOURCE[0]}")/.."
TAG="${1:-}"
VERSION="$(sed -nE 's/^ *MARKETING_VERSION: *"?([^" ]+)"? *$/\1/p' project.yml)"

if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "[ERROR] project.yml 的 MARKETING_VERSION 不是 x.y.z 格式：$VERSION" >&2
  exit 1
fi
if [[ -n "$TAG" && "$TAG" != "v$VERSION" ]]; then
  echo "[ERROR] 标签 $TAG 与 project.yml 的版本 $VERSION 不一致" >&2
  exit 1
fi

REMOTE_TAGS="$(git ls-remote --tags --refs origin 'v*')"
LAST="$(printf '%s\n' "$REMOTE_TAGS" | sed -nE 's#^.*refs/tags/v([0-9]+\.[0-9]+\.[0-9]+)$#\1#p' \
  | { if [[ -n "$TAG" ]]; then grep -vxF "$VERSION" || true; else cat; fi; } | sort -V | tail -n 1)"

echo "上次发布：${LAST:-无}，当前版本：$VERSION"
if [[ -n "$LAST" && ( "$VERSION" == "$LAST" || "$(printf '%s\n%s\n' "$LAST" "$VERSION" | sort -V | tail -n 1)" != "$VERSION" ) ]]; then
  echo "[ERROR] 发布前必须把 project.yml 的 MARKETING_VERSION 改成比 $LAST 更新的版本号" >&2
  exit 1
fi
