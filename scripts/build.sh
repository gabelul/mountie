#!/bin/bash
# Build, bundle, sign and install Sparse Manager.
# Usage: scripts/build.sh [--no-launch]
# Signing identity: set SIGN_ID to a codesign identity hash. Use a real
# Apple Development identity, not ad-hoc (-), or macOS resets the removable
# volume permission (TCC) on every rebuild.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="$HOME/Applications/Sparse Manager.app"
SIGN_ID="${SIGN_ID:--}"

swiftc -O -parse-as-library -framework SwiftUI -framework AppKit \
  Sources/SparseManager.swift -o build-binary

mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
mv build-binary "$APP/Contents/MacOS/Sparse Manager"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/sparse-manager-automount.py "$APP/Contents/Resources/"
codesign --force --deep -s "$SIGN_ID" "$APP"
echo "built: $APP"

if [ "${1:-}" != "--no-launch" ]; then
  pkill -f "Sparse Manager.app" 2>/dev/null || true
  sleep 1
  open -a "$APP"
fi
