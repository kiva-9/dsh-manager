#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
DIST=${1:-"$ROOT/build/dist"}
[ -f "$DIST/provenance.json" ] || { echo "Missing provenance.json" >&2; exit 1; }
[ -f "$DIST/SHA256SUMS" ] || { echo "Missing SHA256SUMS" >&2; exit 1; }
python3 - "$DIST" <<'PYTHON'
import json, pathlib, re, sys

root = pathlib.Path(sys.argv[1])
metadata = json.loads((root / "provenance.json").read_text())
version = metadata["version"]
if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){2}(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?", version):
    raise SystemExit("Invalid Manager version in provenance")
if metadata["architecture"] != "arm64" or not metadata["sourceCommit"] or not metadata["workflowRun"]:
    raise SystemExit("Missing build identity")
digests = {}
for line in (root / "SHA256SUMS").read_text().splitlines():
    match = re.fullmatch(r"([0-9a-f]{64})  ([A-Za-z0-9.+_-]+)", line)
    if not match or match[2] in digests:
        raise SystemExit("Invalid or duplicate checksum entry")
    digests[match[2]] = match[1]
stem = f"DSHManager-{version}-arm64"
for suffix in ("zip", "dmg"):
    if digests.get(f"{stem}.{suffix}") != metadata.get(f"{suffix}SHA256") or not digests.get(f"{stem}.{suffix}"):
        raise SystemExit(f"Provenance and manifest disagree for {suffix}")
if set(digests) != {f"{stem}.zip", f"{stem}.dmg", "sbom.cdx.json", "provenance.json"}:
    raise SystemExit("Incomplete release checksum manifest")
PYTHON
(
    cd "$DIST"
    shasum -a 256 -c SHA256SUMS
)
echo "Candidate verification PASS"
