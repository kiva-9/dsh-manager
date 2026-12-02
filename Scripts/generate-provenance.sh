#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
DIST=${1:-"$ROOT/build/dist"}
DMG=${2:-}
ZIP=${3:-}
mkdir -p "$DIST"

hash_file() {
    if [ -n "$1" ] && [ -f "$1" ]; then shasum -a 256 "$1" | awk '{print $1}'; else echo ""; fi
}

cat > "$DIST/provenance.json" <<EOF
{
  "schemaVersion": 1,
  "product": "DSH Manager",
  "version": "${MARKETING_VERSION:-1.0.0}",
  "sourceCommit": "${GIT_COMMIT:-unknown}",
  "workflowRun": "${GITHUB_RUN_ID:-local}",
  "workflowAttempt": "${GITHUB_RUN_ATTEMPT:-1}",
  "architecture": "arm64",
  "dmgSHA256": "$(hash_file "$DMG")",
  "zipSHA256": "$(hash_file "$ZIP")",
  "signingMode": "${SIGNING_MODE:-ad-hoc}",
  "notarizationStatus": "${NOTARIZATION_STATUS:-not-attempted}"
}
EOF
