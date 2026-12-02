#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP=${1:-"$ROOT/build/DSHManager.app"}
VERSION=${MARKETING_VERSION:-2.0.0}
OUT=${2:-"$ROOT/build/DSHManager-$VERSION-arm64.dmg"}


actual_version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
[ "$actual_version" = "$VERSION" ] || { echo "Expected Manager $VERSION, found $actual_version in $APP. Assemble the requested version first." >&2; exit 1; }
STAGE=$(mktemp -d "${TMPDIR:-/tmp}/dsh-dmg.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
cp -R "$APP" "$STAGE/DSHManager.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "DSH Manager" -srcfolder "$STAGE" -ov -format UDZO "$OUT"
if [ -n "${SIGNING_IDENTITY:-}" ]; then codesign --force --sign "$SIGNING_IDENTITY" --timestamp "$OUT"; fi
hdiutil verify "$OUT"
echo "$OUT"
