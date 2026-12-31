#!/bin/bash
# Build and bundle Mountie.
#   scripts/build.sh              build + install to ~/Applications + launch
#   scripts/build.sh --no-launch  build + install, do not launch
#   scripts/build.sh --dist       build into ./dist only (used by make-dmg.sh)
#
# Signing: SIGN_ID is a codesign identity. Default is ad-hoc ("-"), which
# works but makes macOS ask again for removable-volume access after every
# rebuild. If you have a certificate, SIGN_ID="Apple Development: ..." keeps
# the permission stable.
set -euo pipefail
cd "$(dirname "$0")/.."

SIGN_ID="${SIGN_ID:--}"
if [ "${1:-}" = "--dist" ]; then
  # Build on the internal disk: exFAT drives sprinkle ._ files into the
  # bundle and codesign then refuses to sign it.
  APP="${DIST_APP:-$(mktemp -d)/Mountie.app}"
  mkdir -p "$(dirname "$APP")"
else
  APP="$HOME/Applications/Mountie.app"
fi

swiftc -O -parse-as-library -framework SwiftUI -framework AppKit -framework UserNotifications -framework ServiceManagement \
  -target arm64-apple-macos13.0 \
  Sources/Shell.swift Sources/Models/ImageEntry.swift Sources/Store.swift Sources/Views/Theme.swift Sources/Views/Components.swift Sources/Views/MainViews.swift \
  -o "${TMPDIR:-/tmp}/mountie-build"

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv "${TMPDIR:-/tmp}/mountie-build" "$APP/Contents/MacOS/Mountie"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/mountie-automount.py "$APP/Contents/Resources/"
codesign --force --deep -s "$SIGN_ID" "$APP"
echo "built: $APP"

if [ "${1:-}" = "--dist" ]; then exit 0; fi
if [ "${1:-}" != "--no-launch" ]; then
  pkill -x Mountie 2>/dev/null || true
  sleep 1
  open -a "$APP"
fi
