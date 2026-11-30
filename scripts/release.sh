#!/bin/bash
# Builds a signed release: the app, its zip and appcast.json for the in-app updater.
#
#   RELEASE_KEY=~/.openbeosound/release.key scripts/release.sh
#
# Environment:
#   RELEASE_KEY     private Ed25519 key from `swift scripts/release-key.swift generate` (required)
#   UPDATE_FEED     feed URL built into the app (default: this repository's latest GitHub release)
#   SIGN_IDENTITY   codesign identity, for example "Developer ID Application: …" (default: ad hoc)
#
# Output in .build/dist/, emptied first: OpenBeosound-<version>.zip and appcast.json. Upload both to
# the GitHub release for v<version>. Nothing is uploaded by this script.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
case "${1:-}" in -h|--help) sed -n '2,/^[^#]/s/^# \{0,1\}//p' "$ROOT/scripts/release.sh"; exit 0 ;; esac

: "${RELEASE_KEY:?set RELEASE_KEY to the private key file}"
VERSION="$(tr -d '[:space:]' < VERSION)"

if [ -z "${UPDATE_FEED:-}" ]; then
  REMOTE="$(git remote get-url origin 2>/dev/null || true)"
  SLUG="$(printf '%s' "$REMOTE" | sed -nE 's#^(git@github\.com:|ssh://git@github\.com/|https://github\.com/)([^/]+/[^/]+)/?$#\2#p' | sed -E 's#\.git$##')"
  [ -n "$SLUG" ] || { echo "set UPDATE_FEED, or add a GitHub origin remote" >&2; exit 1; }
  UPDATE_FEED="https://github.com/$SLUG/releases/latest/download/appcast.json"
fi
echo "update feed: $UPDATE_FEED"
UPDATE_PUBLIC_KEY="$(swift scripts/release-key.swift public "$RELEASE_KEY")"
export UPDATE_FEED UPDATE_PUBLIC_KEY

# The app is built for the architecture of the Mac that builds it; releases are for Apple silicon.
[ "$(uname -m)" = arm64 ] || { echo "build releases on a Mac with Apple silicon" >&2; exit 1; }
[ -z "$(git status --porcelain)" ] || { echo "the working tree has uncommitted or untracked files; commit them first" >&2; exit 1; }
[ -n "$(git tag --points-at HEAD --list "v$VERSION")" ] || { echo "HEAD is not tagged v$VERSION; tag the release commit first" >&2; exit 1; }

# Release notes for exactly this version, from CHANGELOG.md, as the plain text Settings › Updates shows:
# "### Features" becomes "Features:", "- item" becomes "• item". Checked before the build: a release
# without notes is a mistake in the changelog, not something to ship.
NOTES="$(awk -v v="## $VERSION" '$0 == v || index($0, v " ") == 1 {on=1; next} /^## / {on=0} on' CHANGELOG.md \
  | sed -E '/^$/d; s/^### (.*)$/\1:/; s/^- /• /')"
grep -q '^• ' <<< "$NOTES" || { echo "CHANGELOG.md has no entries under \"## $VERSION\"" >&2; exit 1; }
! grep -Eq "^## $VERSION .*unreleased" CHANGELOG.md || { echo "the heading for $VERSION in CHANGELOG.md still says unreleased; put the release date there" >&2; exit 1; }

scripts/test.sh
scripts/build-app.sh --zip

# Not .build/release: that is SwiftPM's link to its own build products.
OUT="$ROOT/.build/dist"
rm -rf "$OUT"
mkdir -p "$OUT"
ZIP="$OUT/OpenBeosound-$VERSION.zip"
mv ".build/app/OpenBeosound-$VERSION.zip" "$ZIP"
SIGNATURE="$(swift scripts/release-key.swift sign "$RELEASE_KEY" "$ZIP")"
BUILD_NUM="$(git rev-list --count HEAD)"
MIN_MACOS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' .build/app/OpenBeosound.app/Contents/Info.plist)"
# Link the zip by its tag: a link through releases/latest breaks as soon as a newer release is out.
DOWNLOAD="$(basename "$ZIP")"
case "$UPDATE_FEED" in
  https://github.com/*/releases/latest/download/appcast.json)
    DOWNLOAD="${UPDATE_FEED%/latest/download/appcast.json}/download/v$VERSION/$DOWNLOAD" ;;
esac

python3 -I - "$OUT/appcast.json" "$VERSION" "$BUILD_NUM" "$DOWNLOAD" "$SIGNATURE" "$NOTES" "$MIN_MACOS" <<'PY'
import json, sys, datetime
path, version, build, url, signature, notes, minimum = sys.argv[1:8]
feed = {
    "version": version,
    "build": int(build),
    "notes": notes,
    "url": url,
    "signature": signature,
    "published": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "minimumSystemVersion": minimum,
}
with open(path, "w") as f:
    json.dump(feed, f, indent=2)
    f.write("\n")
PY
echo "release files in $OUT:"
ls -l "$OUT"
