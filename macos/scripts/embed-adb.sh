#!/bin/bash
# Xcode build phase: puts Google's adb into FinderDroid.app/Contents/MacOS/adb and signs it
# with the same identity as the app (required for notarization).
# platform-tools are downloaded once into macos/vendor/ (git-ignored).
set -euo pipefail

VENDOR_DIR="${SRCROOT}/vendor"
ADB="${VENDOR_DIR}/platform-tools/adb"
URL="https://dl.google.com/android/repository/platform-tools-latest-darwin.zip"

if [ ! -x "$ADB" ]; then
    echo "Downloading Android platform-tools…"
    mkdir -p "$VENDOR_DIR"
    TMP_ZIP="$(mktemp -t platform-tools).zip"
    curl -fsSL "$URL" -o "$TMP_ZIP"
    rm -rf "${VENDOR_DIR}/platform-tools"
    unzip -q "$TMP_ZIP" -d "$VENDOR_DIR"
    rm -f "$TMP_ZIP"
fi

DEST="${TARGET_BUILD_DIR}/${EXECUTABLE_FOLDER_PATH}/adb"
cp -f "$ADB" "$DEST"
chmod +x "$DEST"

IDENTITY="${EXPANDED_CODE_SIGN_IDENTITY:--}"
if [ -z "$IDENTITY" ]; then IDENTITY="-"; fi
# Notarization needs a secure timestamp; skip it for ad-hoc/debug builds (works offline).
TIMESTAMP="--timestamp=none"
if [ "$IDENTITY" != "-" ] && [ "${CONFIGURATION}" = "Release" ]; then TIMESTAMP="--timestamp"; fi
codesign --force --options runtime $TIMESTAMP --sign "$IDENTITY" "$DEST"
echo "Embedded adb $("$DEST" version | head -1)"
