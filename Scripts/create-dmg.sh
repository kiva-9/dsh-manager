#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP=${1:-"$ROOT/build/DSHManager.app"}
VERSION=${MARKETING_VERSION:-1.0.0}
OUT=${2:-"$ROOT/build/DSHManager-$VERSION-arm64.dmg"}
STAGE="$ROOT/build/dmg-stage"

rm -r "$STAGE" 2>/dev/null || true
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/DSHManager.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "DSH Manager" -srcfolder "$STAGE" -ov -format UDZO "$OUT"
if [ -n "${SIGNING_IDENTITY:-}" ]; then codesign --force --sign "$SIGNING_IDENTITY" --timestamp "$OUT"; fi
hdiutil verify "$OUT"
echo "$OUT"
