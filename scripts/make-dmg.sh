#!/bin/bash
# Build an unsigned (ad-hoc) Mountie.dmg for a GitHub release.
# Usage: scripts/make-dmg.sh [version]    -> dist/Mountie-<version>.dmg
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="${1:-$(git describe --tags --abbrev=0 2>/dev/null | sed 's/^v//' || echo dev)}"

WORK="$(mktemp -d)"
DIST_APP="$WORK/Mountie.app" scripts/build.sh --dist
STAGE="$WORK/stage"; mkdir "$STAGE"
cp -R "$WORK/Mountie.app" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir -p dist
DMG="dist/Mountie-$VERSION.dmg"
hdiutil create -volname "Mountie" -srcfolder "$STAGE" -ov -format UDZO "$DMG" >/dev/null
rm -rf "$WORK"
shasum -a 256 "$DMG" | tee "$DMG.sha256"
echo "made: $DMG"
