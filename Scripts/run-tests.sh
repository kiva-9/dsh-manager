#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
EVIDENCE=${EVIDENCE_DIR:-"$ROOT/artifacts/acceptance/local-tests"}
mkdir -p "$EVIDENCE"
chmod 700 "$EVIDENCE"
EVIDENCE=$(cd "$EVIDENCE" && pwd)

# Capture each command directly. A tee pipeline would return tee's exit status.
run_logged() {
    log=$1
    shift
    echo "== $* ==" | tee -a "$log"
    if "$@" >> "$log" 2>&1; then
        return 0
    else
        result=$?
        # SwiftPM can print hundreds of passing cases after the first failure.
        awk '/error:|failed:|recorded an issue|Fatal error|Traceback/ && ++shown <= 60' "$log" >&2
        tail -n 60 "$log" >&2
        return "$result"
    fi
}

cd "$ROOT"
log_path="$EVIDENCE/build-and-selftest.log"
: > "$log_path"
run_logged "$log_path" swift build -c release --arch arm64 -Xswiftc -warnings-as-errors
run_logged "$log_path" swift package describe
run_logged "$log_path" .build/release/dsh-smoke self-update
run_logged "$log_path" env LIBDISPATCH_COOPERATIVE_POOL_STRICT=1 python3 Scripts/test-broker-writer-lock.py .build/release/DSHNodeHelper
run_logged "$log_path" sh Scripts/render-ui-snapshots.sh

if xcodebuild -version >/dev/null 2>&1; then
    : > "$EVIDENCE/swift-test.log"
    run_logged "$EVIDENCE/swift-test.log" env DSH_NODE_HELPER="$ROOT/.build/release/DSHNodeHelper" swift test
elif [ "${GITHUB_ACTIONS:-}" = true ]; then
    echo "CI requires full Xcode to run the Swift test suite." >&2
    exit 1
else
    echo "SKIP: full Xcode/XCTest is not installed; the release build, broker, self-update and native renders ran locally." | tee "$EVIDENCE/swift-test.log"
fi

echo "Build and local checks passed. See swift-test.log for XCTest status."
