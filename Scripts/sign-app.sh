#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
IDENTITY=${SIGNING_IDENTITY:-}
[ -n "$IDENTITY" ] || { echo "SIGNING_IDENTITY is required" >&2; exit 1; }

cd "$ROOT"
export SIGNING_IDENTITY="$IDENTITY"
export SIGNING_MODE="developer-id"
sh Scripts/assemble-app.sh "${1:-$ROOT/build/DSHManager.app}"
