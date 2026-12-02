#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP=${1:-"$ROOT/build/DSHManager.app"}
VERSION=${MARKETING_VERSION:-2.0.0}
DIST=${DIST_DIR:-"$ROOT/build/dist"}
DMG="$DIST/DSHManager-$VERSION-arm64.dmg"
ZIP="$DIST/DSHManager-$VERSION-arm64.zip"


cd "$ROOT"
[ -d "$APP" ] || sh Scripts/assemble-app.sh "$APP"
mkdir -p "$DIST"
actual_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
[ "$actual_version" = "$VERSION" ] || { echo "Expected Manager $VERSION, found $actual_version in $APP. Assemble the requested version first." >&2; exit 1; }
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/dsh-dmg.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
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
