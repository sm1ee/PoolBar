#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
DIST="$ROOT/dist"
DMG="$DIST/PoolBar-${VERSION}.dmg"
STAGE="$ROOT/build/dmg-stage"

"$ROOT/build.sh" --universal

rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE" "$DIST"
cp -R "$ROOT/build/PoolBar.app" "$STAGE/PoolBar.app"
ln -s /Applications "$STAGE/Applications"

hdiutil create -volname "PoolBar ${VERSION}" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$STAGE"

(cd "$DIST" && shasum -a 256 "PoolBar-${VERSION}.dmg" > SHA256SUMS)
echo "$DMG"
