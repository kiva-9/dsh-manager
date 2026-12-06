#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "$0")/.."
if [[ "$(uname -m)" != arm64 || "$(go env GOOS)" != darwin || "$(go env GOARCH)" != arm64 || "$(go env CGO_ENABLED)" != 1 ]]; then
  printf 'Packaging requires Apple Silicon macOS with CGO enabled.\n' >&2
  exit 1
fi

out="$PWD/build"
zip=DSH-Manager-macos-arm64.zip
mkdir -p "$out"
stage="$(mktemp -d "$out/.bundle.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
app="$stage/DSH Manager.app"
mkdir -p "$app/Contents/MacOS"
go build -mod=readonly -tags production -trimpath -o "$app/Contents/MacOS/DSHManager" ./cmd/dsh-launcher
cp Res/Info.plist "$app/Contents/Info.plist"
bash scripts/collect-licenses.sh "$app/Contents/Resources/Licenses"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
/usr/bin/ditto -c -k --keepParent "$app" "$stage/$zip"
mv -f -- "$stage/$zip" "$out/$zip"
printf '%s\n' "$out/$zip"
