#!/bin/sh
set -eu
if [ "$#" -lt 1 ] || [ "$#" -gt 2 ] || { [ "$#" -eq 2 ] && [ "$2" != "--interrupt" ]; } || [ ! -f "$1/manifest.json" ] || [ ! -d "$1/prefix" ]; then
    echo "Usage: sh Scripts/run-native-restore.sh /path/to/installed/runtime/generation [--interrupt]" >&2
    exit 2
fi
SOURCE=$(cd "$1" && pwd)
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"
swift build -c release --arch arm64 -Xswiftc -warnings-as-errors >&2
BIN=$(swift build -c release --arch arm64 --show-bin-path)
WORK=$(mktemp -d "${TMPDIR:-/tmp}/dsh-restore-acceptance.XXXXXX")
echo "Isolated state: $WORK" >&2
BUNDLE="$WORK/RestoreProbe.app"
GENERATION="$WORK/state/generations/restore-probe"
mkdir -p "$BUNDLE/Contents/MacOS" "$GENERATION"
for item in prefix install-receipt.json lockfile.json native-code-signatures.json; do
    cp -Rp "$SOURCE/$item" "$GENERATION/"
done
cp Resources/Info.plist "$BUNDLE/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier com.dshmanager.restore-acceptance' "$BUNDLE/Contents/Info.plist"
swiftc -swift-version 6 -parse-as-library -I "$BIN/Modules" -I Sources/CArchive \
    Tools/native-restore/Restore.swift "@$BIN/DSHManager.product/Objects.LinkFileList" -larchive -o "$BUNDLE/Contents/MacOS/DSHManager"
codesign --force --sign - "$BUNDLE" >&2
if [ "${2:-}" = "--interrupt" ]; then
    python3 - "$BUNDLE/Contents/MacOS/DSHManager" "$WORK/state" "$BIN/DSHNodeHelper" "$SOURCE/manifest.json" <<'PYTHON'
import json
import os
import pathlib
import signal
import subprocess
import sys
import time

args = sys.argv[1:]
state_root = pathlib.Path(args[1])
with subprocess.Popen(args) as manager:
    try:
        interrupted = False
        deadline = time.monotonic() + 300
        while manager.poll() is None and time.monotonic() < deadline:
            for file in state_root.glob("instances/*/updates/*/state.json"):
                record = json.loads(file.read_text())
                if not record.get("restoredBackupID") or "switching" not in record["phase"]:
                    continue
                current = file.parents[2] / "current"
                if current.is_symlink() and pathlib.Path(os.readlink(current)).name == record["targetActivationID"]:
                    interrupted = True
                    manager.kill()
                    break
            else:
                time.sleep(0.005)
                continue
            break
    finally:
        if manager.poll() is None:
            manager.kill()
        status = manager.wait()
    if not interrupted or status != -signal.SIGKILL:
        raise SystemExit("Could not interrupt the restore after the pointer switch.")
subprocess.run([*args, "--recover"], check=True)
PYTHON
else
    "$BUNDLE/Contents/MacOS/DSHManager" "$WORK/state" "$BIN/DSHNodeHelper" "$SOURCE/manifest.json"
fi
rm -r "$WORK"
