#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP=${1:-"$ROOT/build/DSHManager.app"}
VERSION=${MARKETING_VERSION:-1.0.0}
BUILD_NUMBER=${BUILD_NUMBER:-1}
BUNDLE_ID=${BUNDLE_ID:-com.dshmanager.app}
SIGNING_IDENTITY=${SIGNING_IDENTITY:-}
GITHUB_REPOSITORY=${DSH_MANAGER_GITHUB_REPOSITORY-kiva-9/dsh-manager}
UPDATE_FEED_URL=${DSH_MANAGER_UPDATE_FEED_URL:-}

cd "$ROOT"
swift build -c release --arch arm64
BIN_DIR=$(swift build -c release --arch arm64 --show-bin-path)
sh Scripts/generate-icon.sh >/dev/null

rm -r "$APP" 2>/dev/null || true
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Helpers" "$APP/Contents/Resources"
cp "$BIN_DIR/DSHManager" "$APP/Contents/MacOS/DSHManager"
cp "$BIN_DIR/DSHNodeHelper" "$APP/Contents/Helpers/DSHNodeHelper"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/PrivacyInfo.xcprivacy "$APP/Contents/Resources/PrivacyInfo.xcprivacy"
cp Resources/RuntimeManifest.schema.json "$APP/Contents/Resources/RuntimeManifest.schema.json"
cp build/DSHManager.icns "$APP/Contents/Resources/DSHManager.icns"
if [ -f CHANGELOG.md ]; then cp CHANGELOG.md "$APP/Contents/Resources/CHANGELOG.md"; fi

PLIST_BUDDY=/usr/libexec/PlistBuddy
"$PLIST_BUDDY" -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
"$PLIST_BUDDY" -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP/Contents/Info.plist"
"$PLIST_BUDDY" -c "Set :CFBundleIdentifier $BUNDLE_ID" "$APP/Contents/Info.plist"
"$PLIST_BUDDY" -c "Set :DSHManagerGitHubRepository $GITHUB_REPOSITORY" "$APP/Contents/Info.plist"
"$PLIST_BUDDY" -c "Set :DSHManagerUpdateFeedURL $UPDATE_FEED_URL" "$APP/Contents/Info.plist"
"$PLIST_BUDDY" -c "Set :CFBundleIconFile DSHManager.icns" "$APP/Contents/Info.plist"

cat > "$APP/Contents/Resources/ManagerBuild.json" <<EOF
{
  "schemaVersion": 1,
  "version": "$VERSION",
  "build": "$BUILD_NUMBER",
  "bundleIdentifier": "$BUNDLE_ID",
  "architecture": "arm64",
  "sourceCommit": "${GIT_COMMIT:-unknown}",
  "sourceDirty": ${SOURCE_DIRTY:-true},
  "signingMode": "${SIGNING_MODE:-ad-hoc}",
  "notarizationStatus": "${NOTARIZATION_STATUS:-not-attempted}"
}
EOF
chmod 755 "$APP/Contents/MacOS/DSHManager" "$APP/Contents/Helpers/DSHNodeHelper"
chmod 644 "$APP/Contents/Info.plist" "$APP/Contents/Resources/"*

if [ -n "$SIGNING_IDENTITY" ]; then
    codesign --force --sign "$SIGNING_IDENTITY" --options runtime --timestamp \
        --entitlements Resources/Entitlements/DSHNodeHelper.entitlements "$APP/Contents/Helpers/DSHNodeHelper"
    codesign --force --sign "$SIGNING_IDENTITY" --options runtime --timestamp \
        --entitlements Resources/Entitlements/DSHManager.entitlements "$APP"
else
    codesign --force --sign - --entitlements Resources/Entitlements/DSHNodeHelper.entitlements "$APP/Contents/Helpers/DSHNodeHelper"
    codesign --force --sign - --entitlements Resources/Entitlements/DSHManager.entitlements "$APP"
fi

sh Scripts/verify-bundle.sh "$APP"
echo "$APP"
