#!/bin/sh
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
swift build -c release --arch arm64 -Xswiftc -warnings-as-errors
BIN=$(swift build -c release --arch arm64 --show-bin-path)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/dsh-native-acceptance.XXXXXX")
BUNDLE="$WORK/Onboarding.app/Contents"
mkdir -p "$BUNDLE/MacOS"
cp Resources/Info.plist "$BUNDLE/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.dshmanager.acceptance' "$BUNDLE/Info.plist"
echo "Isolated acceptance directory: $WORK" >&2
cp "$BIN/DSHNodeHelper" "$WORK/DSHNodeHelper"
mkdir -p "$BUNDLE/Helpers"
cp "$WORK/DSHNodeHelper" "$BUNDLE/Helpers/DSHNodeHelper"
build_check() {
    swiftc -target arm64-apple-macosx14.0 -swift-version 6 -package-name dsh_manager -parse-as-library -I "$BIN/Modules" -I Sources/CArchive \
        "$1" "@$BIN/DSHManager.product/Objects.LinkFileList" -larchive -o "$BUNDLE/MacOS/DSHManager"
}
build_check Tools/native-onboarding/Window.swift
DSHMANAGER_STATE_ROOT="$WORK/window-state" "$BUNDLE/MacOS/DSHManager"
if [ "${1:-}" != "--window-only" ]; then
    build_check Tools/native-onboarding/Onboarding.swift
    "$BUNDLE/MacOS/DSHManager" "$WORK/state" "$WORK/DSHNodeHelper" "$@"
fi
rm -r "$WORK"
