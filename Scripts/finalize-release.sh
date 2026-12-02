#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
DIST=${1:-"$ROOT/build/dist"}
VERSION=${MARKETING_VERSION:-1.0.0}
DMG="DSHManager-$VERSION-arm64.dmg"
ZIP="DSHManager-$VERSION-arm64.zip"

cd "$DIST"
sh "$ROOT/Scripts/generate-provenance.sh" . "$DMG" "$ZIP"
shasum -a 256 "$DMG" "$ZIP" provenance.json sbom.cdx.json > SHA256SUMS
shasum -a 256 -c SHA256SUMS
