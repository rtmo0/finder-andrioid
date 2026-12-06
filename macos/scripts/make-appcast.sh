#!/bin/bash
# Usage: make-appcast.sh <FinderDroid.dmg> <version> <build> <download-url> <output appcast.xml>
# Signs the DMG with the Sparkle EdDSA private key (env SPARKLE_PRIVATE_KEY, base64) and writes
# a one-item appcast. The appcast is uploaded to every GitHub release, so
# https://github.com/<repo>/releases/latest/download/appcast.xml always points to the newest one.
set -euo pipefail

DMG="$1"
VERSION="$2"
BUILD="$3"
URL="$4"
OUT="$5"

: "${SPARKLE_PRIVATE_KEY:?SPARKLE_PRIVATE_KEY is not set}"

SIGN_UPDATE="$(find "${SPARKLE_BIN_DIR:-build/SourcePackages/artifacts}" -name sign_update -type f -perm -u+x | head -1)"
if [ -z "$SIGN_UPDATE" ]; then
    echo "sign_update not found (resolve the Sparkle package first)" >&2
    exit 1
fi

# Prints: sparkle:edSignature="..." length="..."
SIGNATURE_ATTRS="$(echo "$SPARKLE_PRIVATE_KEY" | "$SIGN_UPDATE" --ed-key-file - "$DMG")"
PUB_DATE="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
RELEASE_NOTES_URL="${RELEASE_NOTES_URL:-}"

cat > "$OUT" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>FinderDroid</title>
    <item>
      <title>FinderDroid ${VERSION}</title>
      <pubDate>${PUB_DATE}</pubDate>
      <sparkle:version>${BUILD}</sparkle:version>
      <sparkle:shortVersionString>${VERSION}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
$( [ -n "$RELEASE_NOTES_URL" ] && echo "      <sparkle:fullReleaseNotesLink>${RELEASE_NOTES_URL}</sparkle:fullReleaseNotesLink>" )
      <enclosure url="${URL}" type="application/octet-stream" ${SIGNATURE_ATTRS} />
    </item>
  </channel>
</rss>
EOF
echo "Wrote $OUT"
