#!/usr/bin/env bash
set -euo pipefail
[[ $# == 1 ]]
mkdir -p -- "$1"
out="$(cd -- "$1" && pwd)"
cd -- "$(dirname -- "$0")/.."

# Include bundled assets and the Go modules linked for this build target.
# The user's npm installs DSH separately.
cp -- ../LICENSE "$out/DSH-Manager.txt"
cp -- Res/Lexend-OFL.txt "$out/Lexend-OFL.txt"
goroot="$(go env GOROOT | tr '\\' '/')"
cp -- "$goroot/LICENSE" "$out/Go.txt"
if [[ -f "$goroot/PATENTS" ]]; then cp -- "$goroot/PATENTS" "$out/Go-PATENTS.txt"; fi
modules="$(go list -mod=readonly -tags production -deps -f '{{with .Module}}{{if not .Main}}{{.Path}}{{"\t"}}{{.Dir}}{{end}}{{end}}' ./cmd/dsh-launcher | sort -u)"
while IFS=$'\t' read -r module dir; do
  [[ -n "$module" ]] || continue
  dir="$(printf '%s' "$dir" | tr '\\' '/')"
  name="${module//\//_}"
  found=false
  for file in LICENSE LICENSE.md LICENSE.txt LICENCE COPYING NOTICE NOTICE.txt PATENTS; do
    if [[ -f "$dir/$file" ]]; then
      cp -- "$dir/$file" "$out/$name-$file"
      found=true
    fi
  done
  if [[ "$found" != true ]]; then
    printf 'Missing license notice for %s\n' "$module" >&2
    exit 1
  fi
done <<< "$modules"
