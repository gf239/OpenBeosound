#!/bin/bash
# Runs the development build in check mode (see Sources/OpenBeosound/App/UICheck.swift): every window
# in light and dark as PNG, the full panel through a scan, report.json. Works over SSH on a Mac that
# nobody is logged in to. Speakers on the network are only read, never changed.
#
#   scripts/ui-check.sh            keep the app's saved speakers and panel data
#   scripts/ui-check.sh --fresh    start as a first launch: clear this app's preferences and web data
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
BUNDLE_ID="com.openbeosound.app"

fresh=0
for arg in "$@"; do
  case "$arg" in
    --fresh) fresh=1 ;;
    *) echo "usage: scripts/ui-check.sh [--fresh]" >&2; exit 2 ;;
  esac
done

scripts/build-app.sh --debug >/dev/null

if [ "$fresh" = 1 ]; then
  # Only this app's own data. The saved window frames go with the preferences.
  defaults delete "$BUNDLE_ID" 2>/dev/null || true
  rm -rf "$HOME/Library/WebKit/$BUNDLE_ID" "$HOME/Library/Caches/$BUNDLE_ID" "$HOME/Library/HTTPStorages/$BUNDLE_ID"
fi

OUT="$ROOT/.build/ui-check/$(date -u +%Y%m%d-%H%M%SZ)"
mkdir -p "$OUT"
status=0
OBS_UI_CHECK="$OUT" .build/app/OpenBeosound.app/Contents/MacOS/OpenBeosound 2> >(grep --line-buffered '^UI check:' >&2) || status=$?
ln -sfn "$OUT" "$ROOT/.build/ui-check/latest"
echo "pictures and report.json in $OUT"
exit "$status"
