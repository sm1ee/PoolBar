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

# Optional Apple notarization. Store credentials once with:
#   xcrun notarytool store-credentials "poolbar-notary" --apple-id ... --team-id ... --password ...
# Then release with:
#   POOLBAR_REQUIRE_SIGNING=1 \
#   POOLBAR_SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
#   POOLBAR_NOTARY_PROFILE="poolbar-notary" ./build-dmg.sh
if [[ -n "${POOLBAR_NOTARY_PROFILE:-}" ]]; then
  xcrun notarytool submit "$DMG" --keychain-profile "$POOLBAR_NOTARY_PROFILE" --wait
  xcrun stapler staple "$DMG"
elif [[ "${POOLBAR_REQUIRE_NOTARIZATION:-0}" == "1" ]]; then
  echo "error: POOLBAR_REQUIRE_NOTARIZATION=1 but POOLBAR_NOTARY_PROFILE is not set" >&2
  exit 1
else
  echo "warning: DMG was not notarized (set POOLBAR_NOTARY_PROFILE for release builds)" >&2
fi

(cd "$DIST" && shasum -a 256 "PoolBar-${VERSION}.dmg" > SHA256SUMS)
echo "$DMG"
