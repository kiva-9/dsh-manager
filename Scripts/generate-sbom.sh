#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
DIST=${1:-"$ROOT/build/dist"}
mkdir -p "$DIST"
cd "$ROOT"

swift package show-dependencies --format json > "$DIST/swiftpm-dependencies.json"
swift package describe --type json > "$DIST/swiftpm-package.json"
SWIFT_VERSION=$(swift --version 2>&1 | tr '\n' ' ')
SDK_VERSION=$(xcrun --sdk macosx --show-sdk-version)

python3 - "$DIST" "$SWIFT_VERSION" "$SDK_VERSION" "${MARKETING_VERSION:-2.0.0}" <<'PY'
import json, sys, pathlib, datetime
root = pathlib.Path(sys.argv[1])
deps = json.loads((root / "swiftpm-dependencies.json").read_text())
components = []
def walk(node):
    name = node.get("name") or node.get("identity")
    version = node.get("version") or "unknown"
    if name:
        components.append({"type": "library", "name": name, "version": version})
    for child in node.get("dependencies", []):
        walk(child)
walk(deps)
sbom = {
    "bomFormat": "CycloneDX",
    "specVersion": "1.5",
    "serialNumber": "urn:uuid:" + str(__import__("uuid").uuid4()),
    "version": 1,
    "metadata": {
        "timestamp": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "tools": [{"vendor": "Apple", "name": "Swift", "version": sys.argv[2]}, {"vendor": "Apple", "name": "macOS SDK", "version": sys.argv[3]}],
        "component": {"type": "application", "name": "DSH Manager", "version": sys.argv[4]}
    },
    "components": components
}
(root / "sbom.cdx.json").write_text(json.dumps(sbom, indent=2, ensure_ascii=False) + "\n")
PY
