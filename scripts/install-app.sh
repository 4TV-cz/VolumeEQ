#!/usr/bin/env bash
# Installs build/VolumeEQ.app into /Applications (replacing an older copy) and launches it.
# The running VolumeEQ is quit first; macOS privacy permissions carry over (same bundle ID + signing identity).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SOURCE="$ROOT/build/VolumeEQ.app"
DEST="${DEST:-/Applications/VolumeEQ.app}"
BUNDLE_ID="$(plutil -extract CFBundleIdentifier raw "$SOURCE/Contents/Info.plist")"

[[ -d "$SOURCE" ]] || { echo "No $SOURCE — run make app (or make release) first." >&2; exit 1; }
codesign --verify --strict "$SOURCE"

if pgrep -f "VolumeEQ.app/Contents/MacOS/VolumeEQ" >/dev/null; then
  echo "▸ Quitting the running VolumeEQ"
  osascript -e "tell application id \"$BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
  for _ in $(seq 1 50); do
    pgrep -f "VolumeEQ.app/Contents/MacOS/VolumeEQ" >/dev/null || break
    sleep 0.1
  done
  pkill -f "VolumeEQ.app/Contents/MacOS/VolumeEQ" 2>/dev/null || true
fi

echo "▸ Installing to $DEST"
rm -rf "$DEST"
ditto "$SOURCE" "$DEST"
codesign --verify --strict "$DEST"
# Only the installed copy should be registered with Launch Services (it handles volumeeq:// URLs); build/ gets
# registered whenever it's launched (make run).
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
"$LSREGISTER" -u "$SOURCE" >/dev/null 2>&1 || true
"$LSREGISTER" -f "$DEST" >/dev/null 2>&1 || true

VERSION="$(plutil -extract CFBundleShortVersionString raw "$DEST/Contents/Info.plist")"
BUILD="$(plutil -extract CFBundleVersion raw "$DEST/Contents/Info.plist")"
open "$DEST"
echo "✓ VolumeEQ $VERSION (build $BUILD) installed and running from $DEST"
