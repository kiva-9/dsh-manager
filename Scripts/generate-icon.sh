#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SOURCE="$ROOT/Resources/AppIcon.png"
ICONSET="$ROOT/build/DSHManager.iconset"
OUTPUT="$ROOT/build/DSHManager.icns"

[ -f "$SOURCE" ] || { echo "Missing icon source: $SOURCE" >&2; exit 1; }
rm -r "$ICONSET" 2>/dev/null || true
mkdir -p "$ICONSET"

for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$SOURCE" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$SOURCE" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done

iconutil -c icns "$ICONSET" -o "$OUTPUT"
echo "$OUTPUT"
