#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "$0")/.."
if [[ "$(uname -m)" != arm64 || "$(go env GOOS)" != darwin || "$(go env GOARCH)" != arm64 || "$(go env CGO_ENABLED)" != 1 ]]; then
  printf 'Packaging requires Apple Silicon macOS with CGO enabled.\n' >&2
  exit 1
fi

export MACOSX_DEPLOYMENT_TARGET="$(/usr/bin/plutil -extract LSMinimumSystemVersion raw -o - Res/Info.plist)"
export CGO_CFLAGS="${CGO_CFLAGS:--O2 -g} -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
export CGO_LDFLAGS="${CGO_LDFLAGS:--O2 -g} -mmacosx-version-min=$MACOSX_DEPLOYMENT_TARGET"
build_flags=(-mod=readonly -tags production -trimpath)
if [[ -n "${DSH_UPDATE_BUILD_VERSION:-}" || -n "${DSH_UPDATE_PUBLIC_KEY:-}" ]]; then
  go run -mod=readonly ./cmd/dsh-update validate-build
  update_package=github.com/kiva-9/dsh-manager/launcher/internal/appupdate
  build_flags+=(-ldflags "-X $update_package.BuildVersion=$DSH_UPDATE_BUILD_VERSION -X $update_package.BuildPublicKey=$DSH_UPDATE_PUBLIC_KEY")
fi

out="$PWD/build"
zip=DSH-Manager-macos-arm64.zip
mkdir -p "$out"
stage="$(mktemp -d "$out/.bundle.XXXXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
app="$stage/DSH Manager.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
go build "${build_flags[@]}" -o "$app/Contents/MacOS/DSHManager" ./cmd/dsh-launcher
cp Res/Info.plist "$app/Contents/Info.plist"
if [[ -n "${DSH_UPDATE_BUILD_VERSION:-}" ]]; then
  bundle_version="${DSH_UPDATE_BUILD_VERSION#v}"
  bundle_version="${bundle_version%%-*}"
  /usr/bin/plutil -replace CFBundleShortVersionString -string "$bundle_version" "$app/Contents/Info.plist"
  /usr/bin/plutil -replace CFBundleVersion -string "$bundle_version" "$app/Contents/Info.plist"
fi
/usr/bin/sips -s format icns internal/desktop/frontend/mark.png --out "$app/Contents/Resources/DSHManager.icns" >/dev/null
bash scripts/collect-licenses.sh "$app/Contents/Resources/Licenses"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign - "$app"
/usr/bin/codesign --verify --strict "$app"
# Avoid a separate __MACOSX resource-fork directory; the updater expects one .app root.
/usr/bin/ditto -c -k --norsrc --keepParent "$app" "$stage/$zip"
mv -f -- "$stage/$zip" "$out/$zip"
printf '%s\n' "$out/$zip"
