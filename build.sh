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
  "$ROOT/SourceClients.swift"
  "$ROOT/PoolBarStore.swift"
  "$ROOT/PoolBarUpdater.swift"
  "$ROOT/PoolBarSettings.swift"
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
# Optional stable signing identity (e.g. a local self-signed cert) keeps macOS privacy grants such as
# Local Network across rebuilds. Defaults to ad-hoc so release builds are unchanged.
codesign --force --deep --sign "${POOLBAR_SIGN_IDENTITY:--}" "$APP"
echo "Built $APP ($VERSION)"
