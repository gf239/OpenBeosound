#!/bin/bash
# Builds a signed release: the app, its zip, and appcast.json for the in-app updater.
#
#   RELEASE_KEY=~/.openbeosound/release.key scripts/release.sh
#
# Environment:
#   RELEASE_KEY     private Ed25519 key from `swift scripts/release-key.swift generate` (required)
#   UPDATE_FEED     feed URL built into the app (default: this repository's latest GitHub release)
#   SIGN_IDENTITY   codesign identity, e.g. "Developer ID Application: …" (default: ad-hoc)
#
# Output in .build/dist/, emptied first: OpenBeosound-<version>.zip and appcast.json. Upload both to
# the GitHub release for v<version>. Nothing is uploaded by this script.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

: "${RELEASE_KEY:?set RELEASE_KEY to the private key file}"
VERSION="$(tr -d '[:space:]' < VERSION)"

if [ -z "${UPDATE_FEED:-}" ]; then
  REMOTE="$(git remote get-url origin 2>/dev/null || true)"
  SLUG="$(printf '%s' "$REMOTE" | sed -E 's#^(git@github\.com:|https://github\.com/)##; s#\.git$##')"
  [ -n "$SLUG" ] && [ "$SLUG" != "$REMOTE" ] || { echo "set UPDATE_FEED, or add a GitHub origin remote" >&2; exit 1; }
  UPDATE_FEED="https://github.com/$SLUG/releases/latest/download/appcast.json"
fi
UPDATE_PUBLIC_KEY="$(swift scripts/release-key.swift public "$RELEASE_KEY")"
export UPDATE_FEED UPDATE_PUBLIC_KEY

[ -z "$(git status --porcelain)" ] || { echo "the working tree has uncommitted or untracked files; commit them first" >&2; exit 1; }

# Release notes for exactly this version, from CHANGELOG.md, as the plain text Settings › Updates shows:
# "### Features" becomes "Features:", "- item" becomes "• item". Checked before the build: a release
# without notes is a mistake in the changelog, not something to ship.
NOTES="$(awk -v v="## $VERSION" '$0 == v || index($0, v " ") == 1 {on=1; next} /^## / {on=0} on' CHANGELOG.md \
  | sed -E '/^$/d; s/^### (.*)$/\1:/; s/^- /• /')"
[ -n "$NOTES" ] || { echo "CHANGELOG.md has no entries under \"## $VERSION\"" >&2; exit 1; }

scripts/build-app.sh --zip

# Not .build/release: that is SwiftPM's link to its own build products.
OUT="$ROOT/.build/dist"
rm -rf "$OUT"
mkdir -p "$OUT"
ZIP="$OUT/OpenBeosound-$VERSION.zip"
mv ".build/app/OpenBeosound-$VERSION.zip" "$ZIP"
SIGNATURE="$(swift scripts/release-key.swift sign "$RELEASE_KEY" "$ZIP")"
BUILD_NUM="$(git rev-list --count HEAD)"

python3 -I - "$OUT/appcast.json" "$VERSION" "$BUILD_NUM" "$(basename "$ZIP")" "$SIGNATURE" "$NOTES" <<'PY'
import json, sys, datetime
path, version, build, url, signature, notes = sys.argv[1:7]
feed = {
    "version": version,
    "build": int(build),
    "notes": notes,
    "url": url,
    "signature": signature,
    "published": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "minimumSystemVersion": "14.0",
}
with open(path, "w") as f:
    json.dump(feed, f, indent=2)
    f.write("\n")
PY
echo "release files in $OUT:"
ls -l "$OUT"
