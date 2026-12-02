#!/bin/sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
DIST=${1:-"$ROOT/build/dist"}
TAG=${RELEASE_TAG:-}
[ "${PUBLISH_APPROVED:-no}" = "yes" ] || { echo "Publishing requires explicit approval (PUBLISH_APPROVED=yes)." >&2; exit 1; }
[ -n "$TAG" ] || { echo "RELEASE_TAG is required." >&2; exit 1; }
[ -n "${GH_REPO:-}" ] || { echo "GH_REPO is required." >&2; exit 1; }

cd "$ROOT"
sh Scripts/verify-candidate.sh "$DIST"
commit=${GIT_COMMIT:?GIT_COMMIT is required}
version=${MARKETING_VERSION:-2.0.0}
[ "$TAG" = "v$version" ] || { echo "Release tag does not match the package version." >&2; exit 1; }

# An existing tag takes precedence over gh's --target. Check lightweight
# tags and the peeled commit of annotated tags before publishing.
remote_refs=$(git ls-remote --tags origin "refs/tags/$TAG" "refs/tags/$TAG^{}")
tag_commit=$(printf '%s\n' "$remote_refs" | tail -n 1 | cut -f 1)
[ -z "$tag_commit" ] || [ "$tag_commit" = "$commit" ] || { echo "Tag points to a different commit." >&2; exit 1; }

gh release view "$TAG" --repo "$GH_REPO" >/dev/null 2>&1 && { echo "Release already exists: $TAG" >&2; exit 1; }
gh release create "$TAG" "$DIST/DSHManager-$version-arm64.zip" "$DIST/DSHManager-$version-arm64.dmg" "$DIST/SHA256SUMS" "$DIST/sbom.cdx.json" "$DIST/provenance.json" \
    --repo "$GH_REPO" --target "$commit" --title "DSH Manager $TAG" --notes "DSH Manager release $TAG"
