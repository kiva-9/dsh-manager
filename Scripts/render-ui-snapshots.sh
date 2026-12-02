#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT=${1:-"$ROOT/artifacts/acceptance/visual"}
cd "$ROOT"
mkdir -p "$OUT"
swift run --quiet ui-snapshot "$OUT"
