#!/bin/bash
# Usage: make-dmg.sh <path/to/FinderDroid.app> <output.dmg>
# Builds a compressed DMG with the app and an /Applications shortcut for drag-and-drop install.
set -euo pipefail

APP="$1"
DMG="$2"
VOLUME_NAME="FinderDroid"

STAGING="$(mktemp -d)"
trap 'rm -rf "$STAGING"' EXIT

cp -R "$APP" "$STAGING/"
ln -s /Applications "$STAGING/Applications"

rm -f "$DMG"
hdiutil create -volname "$VOLUME_NAME" -srcfolder "$STAGING" -ov -format UDZO -fs HFS+ "$DMG"
echo "Created $DMG"
