#!/usr/bin/env bash
# Builds VolumeEQ with SwiftPM and wraps it into a signed .app bundle — no Xcode required.
#
#   scripts/bundle-app.sh                         # release build → build/VolumeEQ.app
#   CONFIG=debug scripts/bundle-app.sh
#   SIGN_IDENTITY=- scripts/bundle-app.sh         # force ad-hoc signing
#   SIGN_IDENTITY="Developer ID Application: Company (TEAMID)" scripts/bundle-app.sh   # for notarization
#
# Settings → About shows the build number (BUILD_NUMBER, default: the git commit count, stamped into CFBundleVersion)
# and the release date (RELEASE_DATE, default: now, ISO 8601 UTC, stamped into VolumeEQReleaseDate).
#
# By default it signs with the shared local identity from ../_cert (see ../_cert/README.md), so the System Audio
# Recording and Accessibility permissions survive rebuilds. Without it, it falls back to ad-hoc signing, and macOS
# asks for the permissions again after every rebuild.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="VolumeEQ"
CONFIG="${CONFIG:-release}"
CERT_TOOL="${CERT_TOOL:-$ROOT/../_cert/signing-cert.sh}"
if [[ -z "${SIGN_IDENTITY:-}" ]]; then
  if [[ -x "$CERT_TOOL" ]]; then SIGN_IDENTITY="$("$CERT_TOOL" identity)"; else SIGN_IDENTITY="-"; fi
fi
PACKAGE_DIR="$ROOT/VolumeEQ"
APP="$ROOT/build/$APP_NAME.app"

echo "▸ Building $APP_NAME ($CONFIG)"
swift build --package-path "$PACKAGE_DIR" -c "$CONFIG" --product "$APP_NAME"
BIN_DIR="$(swift build --package-path "$PACKAGE_DIR" -c "$CONFIG" --show-bin-path)"

echo "▸ Assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN_DIR/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp "$PACKAGE_DIR/Resources/Info.plist" "$APP/Contents/Info.plist"
BUILD_NUMBER="${BUILD_NUMBER:-$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)}"
RELEASE_DATE="${RELEASE_DATE:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}"
plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$APP/Contents/Info.plist"
plutil -replace VolumeEQReleaseDate -string "$RELEASE_DATE" "$APP/Contents/Info.plist"
echo "▸ Build $BUILD_NUMBER, released $RELEASE_DATE"
# SwiftPM resource bundles (none yet) would be copied into Contents/Resources here.
find "$BIN_DIR" -maxdepth 1 -name "*.bundle" -exec cp -R {} "$APP/Contents/Resources/" \;

echo "▸ Signing with identity: $SIGN_IDENTITY"
TIMESTAMP_FLAG="--timestamp"
[[ "$SIGN_IDENTITY" == "-" ]] && TIMESTAMP_FLAG="--timestamp=none"
codesign --force --options runtime "$TIMESTAMP_FLAG" \
  --entitlements "$PACKAGE_DIR/Resources/VolumeEQ.entitlements" \
  --sign "$SIGN_IDENTITY" "$APP"
codesign --verify --strict "$APP"

echo "✓ $APP"
