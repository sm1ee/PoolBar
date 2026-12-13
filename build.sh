#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
APP="$ROOT/build/PoolBar.app"
VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
UNIVERSAL=false

for arg in "$@"; do
  case "$arg" in
    --universal) UNIVERSAL=true ;;
  esac
done

SOURCES=(
  "$ROOT/PoolBarCore.swift"
  "$ROOT/GlobalHotKey.swift"
  "$ROOT/LocalUsageScanner.swift"
  "$ROOT/ProviderStatusMonitor.swift"
  "$ROOT/DirectAuthService.swift"
  "$ROOT/GatewayUsage.swift"
  "$ROOT/GatewaySources.swift"
  "$ROOT/SourceClients.swift"
  "$ROOT/PoolBarStore.swift"
  "$ROOT/PoolBarUpdater.swift"
  "$ROOT/PoolBarSettings.swift"
  "$ROOT/PoolBarCLI.swift"
  "$ROOT/AgentSkills.swift"
  "$ROOT/PoolBarUI.swift"
)

FRAMEWORKS=(
  -framework AppKit
  -framework SwiftUI
  -framework Combine
  -framework Security
  -framework ServiceManagement
  -framework Carbon
  -framework UserNotifications
  -framework CryptoKit
  -lsqlite3
)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

if [[ "$UNIVERSAL" == "true" ]]; then
  xcrun swiftc -O -parse-as-library -target arm64-apple-macos13.0 "${SOURCES[@]}" "${FRAMEWORKS[@]}" -o "$ROOT/build/PoolBar-arm64"
  xcrun swiftc -O -parse-as-library -target x86_64-apple-macos13.0 "${SOURCES[@]}" "${FRAMEWORKS[@]}" -o "$ROOT/build/PoolBar-x86_64"
  lipo -create "$ROOT/build/PoolBar-arm64" "$ROOT/build/PoolBar-x86_64" -output "$APP/Contents/MacOS/PoolBar"
  rm -f "$ROOT/build/PoolBar-arm64" "$ROOT/build/PoolBar-x86_64"
else
  ARCH="$(uname -m)"
  # A shell running under Rosetta reports x86_64; build for the real CPU so the app is not translated.
  if [[ "$(sysctl -n hw.optional.arm64 2>/dev/null)" == "1" ]]; then ARCH="arm64"; fi
  xcrun swiftc -O -parse-as-library -target "${ARCH}-apple-macos13.0" "${SOURCES[@]}" "${FRAMEWORKS[@]}" -o "$APP/Contents/MacOS/PoolBar"
fi

# Lowercase CLI launcher. It lives in Resources because macOS installs commonly use a
# case-insensitive filesystem where Contents/MacOS/poolbar would collide with PoolBar.
cat > "$APP/Contents/Resources/poolbar" <<'CLIEOF'
#!/bin/sh
# Resolve user-level symlinks before exec so the target binary keeps its app-bundle identity.
SOURCE="$0"
while [ -L "$SOURCE" ]; do
  DIR="$(cd -P "$(dirname "$SOURCE")" >/dev/null 2>&1 && pwd)"
  TARGET="$(readlink "$SOURCE")"
  case "$TARGET" in
    /*) SOURCE="$TARGET" ;;
    *) SOURCE="$DIR/$TARGET" ;;
  esac
done
DIR="$(cd -P "$(dirname "$SOURCE")" >/dev/null 2>&1 && pwd)"
# Always the CLI: a bare `poolbar` prints help instead of starting another menu bar instance.
POOLBAR_CLI=1 exec "$DIR/../MacOS/PoolBar" "$@"
CLIEOF
chmod +x "$APP/Contents/Resources/poolbar"

# Agent skill shipped with the app (Settings → Agents and `poolbar skill install` copy it out).
mkdir -p "$APP/Contents/Resources/skills"
cp -R "$ROOT/skills/poolbar" "$APP/Contents/Resources/skills/poolbar"

ICON_FILE="$ROOT/assets/AppIcon.icns"
if [[ ! -f "$ICON_FILE" && -f "$ROOT/assets/make-icon.swift" ]]; then
  ICONSET_DIR="$ROOT/build/AppIcon.iconset"
  rm -rf "$ICONSET_DIR"
  xcrun swift "$ROOT/assets/make-icon.swift" "$ICONSET_DIR"
  iconutil -c icns "$ICONSET_DIR" -o "$ICON_FILE"
  rm -rf "$ICONSET_DIR"
fi
if [[ -f "$ICON_FILE" ]]; then
  cp "$ICON_FILE" "$APP/Contents/Resources/AppIcon.icns"
fi

sed "s/<string>0\.1\.0<\/string>/<string>${VERSION}<\/string>/g" "$ROOT/Info.plist" > "$APP/Contents/Info.plist"
# Optional stable signing identity keeps macOS privacy grants such as Local Network across rebuilds.
# Release builds can require it with POOLBAR_REQUIRE_SIGNING=1 so an ad-hoc DMG is never produced accidentally.
SIGN_IDENTITY="${POOLBAR_SIGN_IDENTITY:-}"
# A plain local ./build.sh falls back to the self-signed "PoolBar Local Signing" identity when it exists,
# so rebuilding never swaps in a fresh ad-hoc identity and drops the Local Network grant.
# Set POOLBAR_SIGN_IDENTITY=- to force ad-hoc; --universal (release) builds never use the fallback.
if [[ -z "$SIGN_IDENTITY" && "$UNIVERSAL" != "true" ]] \
  && security find-identity -p codesigning 2>/dev/null | grep -q '"PoolBar Local Signing"'; then
  SIGN_IDENTITY="PoolBar Local Signing"
fi
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
if [[ "${POOLBAR_REQUIRE_SIGNING:-0}" == "1" && "$SIGN_IDENTITY" == "-" ]]; then
  echo "error: POOLBAR_REQUIRE_SIGNING=1 but POOLBAR_SIGN_IDENTITY is not set" >&2
  echo "example: POOLBAR_SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)' ./build-dmg.sh" >&2
  exit 1
fi
codesign --force --deep --sign "$SIGN_IDENTITY" "$APP"
echo "Built $APP ($VERSION)"
