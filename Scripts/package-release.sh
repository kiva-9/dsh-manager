#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP=${1:-"$ROOT/build/DSHManager.app"}
VERSION=${MARKETING_VERSION:-1.0.0}
DIST=${DIST_DIR:-"$ROOT/build/dist"}
DMG="$DIST/DSHManager-$VERSION-arm64.dmg"
ZIP="$DIST/DSHManager-$VERSION-arm64.zip"
STAGE="$ROOT/build/dmg-stage"

cd "$ROOT"
[ -d "$APP" ] || sh Scripts/assemble-app.sh "$APP"
mkdir -p "$DIST"
rm -r "$STAGE" 2>/dev/null || true
mkdir -p "$STAGE"
cp -R "$APP" "$STAGE/DSHManager.app"
ln -s /Applications "$STAGE/Applications"

hdiutil create -volname "DSH Manager" -srcfolder "$STAGE" -ov -format UDZO "$DMG"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

if [ -n "${SIGNING_IDENTITY:-}" ]; then
    codesign --force --sign "$SIGNING_IDENTITY" --timestamp "$DMG"
fi

sh Scripts/generate-sbom.sh "$DIST"
sh Scripts/finalize-release.sh "$DIST"

hdiutil verify "$DMG"
echo "$DMG"
echo "$ZIP"
