#!/usr/bin/env bash
# Builds a signed VolumeEQ release: release/<version>/VolumeEQ-<version>.zip, .dmg and SHA256SUMS.txt.
#
#   scripts/release.sh                  # version from VolumeEQ/Resources/Info.plist
#   VERSION=0.2.0 scripts/release.sh    # bump the version in Info.plist first (commit it afterwards)
#   scripts/release.sh --install        # then install into /Applications and launch (scripts/install-app.sh)
#   ALLOW_DIRTY=1 scripts/release.sh    # build even with uncommitted changes (the build number won't identify it)
#
# Each version gets its own folder; building the same version again replaces only that folder.
# The build number (CFBundleVersion) is the git commit count. Signing uses the shared identity from ../_cert
# (see scripts/bundle-app.sh); for other Macs you need a Developer ID + notarization (README → Distribution).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLIST="$ROOT/VolumeEQ/Resources/Info.plist"
APP="$ROOT/build/VolumeEQ.app"

# The build number is the commit count, so it only identifies a build of a clean tree.
DIRTY="$(git -C "$ROOT" status --porcelain 2>/dev/null | head -1 || true)"
if [[ -n "$DIRTY" && -z "${ALLOW_DIRTY:-}" ]]; then
  echo "Uncommitted changes; commit them first or set ALLOW_DIRTY=1." >&2
  exit 1
fi
if [[ -n "${VERSION:-}" ]]; then
  plutil -replace CFBundleShortVersionString -string "$VERSION" "$PLIST"
  echo "▸ Version set to $VERSION in Info.plist (commit it)"
fi
VERSION="$(plutil -extract CFBundleShortVersionString raw "$PLIST")"
BUILD_NUMBER="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 1)"
OUT="$ROOT/release/$VERSION"
echo "▸ VolumeEQ $VERSION (build $BUILD_NUMBER)${DIRTY:+ — uncommitted changes included}"

echo "▸ Tests"
make -C "$ROOT" --no-print-directory test >/dev/null

CONFIG=release BUILD_NUMBER="$BUILD_NUMBER" "$ROOT/scripts/bundle-app.sh"

echo "▸ Packaging into $OUT"
rm -rf "$OUT"
mkdir -p "$OUT"
NAME="VolumeEQ-$VERSION"
ditto -c -k --keepParent "$APP" "$OUT/$NAME.zip"

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
ditto "$APP" "$STAGE/VolumeEQ.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -quiet -volname "VolumeEQ $VERSION" -srcfolder "$STAGE" -ov -format UDZO "$OUT/$NAME.dmg"
IDENTITY="$(codesign -dv --verbose=2 "$APP" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
if [[ -n "$IDENTITY" ]]; then
  codesign --force --sign "$IDENTITY" --timestamp "$OUT/$NAME.dmg"
fi

(cd "$OUT" && shasum -a 256 "$NAME.zip" "$NAME.dmg" > SHA256SUMS.txt)
echo "✓ $OUT/$NAME.zip"
echo "✓ $OUT/$NAME.dmg"
echo "✓ $OUT/SHA256SUMS.txt"

if [[ "${1:-}" == "--install" ]]; then
  "$ROOT/scripts/install-app.sh"
fi
