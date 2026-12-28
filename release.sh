#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 ]]; then
  echo "Usage: ./release.sh <version> [release_notes]"
  echo "Example: ./release.sh 1.1.0 \"Đổi tên GODA AI, sửa badge Messenger, thêm cập nhật trong app\""
  exit 1
fi

VERSION="$1"
NOTES="${2:-Phiên bản GODA Chat v$VERSION}"
GITHUB_REPO="${GITHUB_REPO:-phannhatgoda/GODA-Chat}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

cd "$SCRIPT_DIR"
BUILD_NUMBER="$(date +%Y%m%d%H)"
VERSION="$VERSION" BUILD_NUMBER="$BUILD_NUMBER" GITHUB_REPO="$GITHUB_REPO" ./build.sh --dist --install

ZIP_PATH="$SCRIPT_DIR/dist/GODA-Chat-$VERSION.zip"
DMG_PATH="$SCRIPT_DIR/dist/GODA-Chat-$VERSION.dmg"

echo "==> Publishing GitHub Release v$VERSION to $GITHUB_REPO..."
gh release create "v$VERSION" "$ZIP_PATH" "$DMG_PATH" \
  --repo "$GITHUB_REPO" \
  --title "GODA Chat v$VERSION" \
  --notes "$NOTES"

echo "==> Done! Users can update in 1 click or download from:"
echo "https://github.com/$GITHUB_REPO/releases/tag/v$VERSION"
