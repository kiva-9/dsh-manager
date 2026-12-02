#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
APP=${1:-"$ROOT/build/DSHManager.app"}
PLIST_BUDDY=/usr/libexec/PlistBuddy

[ -d "$APP" ] || { echo "Missing app: $APP" >&2; exit 1; }
[ -x "$APP/Contents/MacOS/DSHManager" ] || { echo "Missing main executable" >&2; exit 1; }
[ -x "$APP/Contents/Helpers/DSHNodeHelper" ] || { echo "Missing helper executable" >&2; exit 1; }
[ -f "$APP/Contents/Resources/PrivacyInfo.xcprivacy" ] || { echo "Missing privacy manifest" >&2; exit 1; }
[ -f "$APP/Contents/Resources/DSHManager.icns" ] || { echo "Missing app icon" >&2; exit 1; }

[ "$("$PLIST_BUDDY" -c 'Print :LSUIElement' "$APP/Contents/Info.plist" 2>/dev/null)" = "true" ] || {
    echo "LSUIElement must be true" >&2; exit 1;
}
[ "$("$PLIST_BUDDY" -c 'Print :CFBundleIdentifier' "$APP/Contents/Info.plist")" = "com.dshmanager.app" ] || {
    echo "Unexpected bundle identifier" >&2; exit 1;
}
[ "$(lipo -archs "$APP/Contents/MacOS/DSHManager")" = "arm64" ] || { echo "Main app is not arm64" >&2; exit 1; }
[ "$(lipo -archs "$APP/Contents/Helpers/DSHNodeHelper")" = "arm64" ] || { echo "Helper is not arm64" >&2; exit 1; }

if otool -L "$APP/Contents/MacOS/DSHManager" | grep -q '/WebKit.framework/'; then
    echo "Manager must not link WebKit" >&2; exit 1
fi

codesign --verify --deep --strict --verbose=2 "$APP"
plutil -lint "$APP/Contents/Info.plist" "$APP/Contents/Resources/PrivacyInfo.xcprivacy"
echo "Bundle verification PASS: $APP"
