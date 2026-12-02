#!/bin/bash
# Runs the debug build in check mode (see Sources/OpenBeosound/App/UICheck.swift): every window
# in light and dark as PNG, the full panel through a scan, every tab of the first speaker's card and of
# a pair's secondary's, what the panel keeps folded (Setup, Log, the pair's Details, the Layout menu,
# the pairing wizard's first step, a tooltip), report.json. Works over SSH on a Mac that nobody is
# logged in to. Speakers on the network are only read, never changed.
#
#   scripts/ui-check.sh              keep the app's saved speakers and panel data
#   scripts/ui-check.sh --fresh      start as a first launch: erase the settings and panel data of
#                                    OpenBeosound on this Mac, including those of an installed copy
#   scripts/ui-check.sh --pictures   also redraw the README's pictures in docs/images
#
# For the pictures the check waits until the link charts are full (two minutes), moves this Mac's
# subnet to 192.168.0.0 (an address keeps its place in the subnet), shows serial numbers,
# MAC addresses, the Wi-Fi name and Bluetooth device names as made-up ones, shows times in UTC, and
# leaves out what is playing. Look at every picture before you commit it.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
BUNDLE_ID="com.openbeosound.app"

fresh=0
pictures=0
for arg in "$@"; do
  case "$arg" in
    --fresh) fresh=1 ;;
    --pictures) pictures=1 ;;
    -h|--help) sed -n '2,/^[^#]/s/^# \{0,1\}//p' "$ROOT/scripts/ui-check.sh"; exit 0 ;;
    *) echo "usage: scripts/ui-check.sh [--fresh] [--pictures]" >&2; exit 2 ;;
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
if [ "$pictures" = 1 ]; then export OBS_UI_PICTURES=1; fi
OBS_UI_CHECK="$OUT" .build/app/OpenBeosound.app/Contents/MacOS/OpenBeosound 2> >(grep --line-buffered '^UI check:' >&2) || status=$?
ln -sfn "$OUT" "$ROOT/.build/ui-check/latest"
echo "pictures and report.json in $OUT"

if [ "$pictures" = 1 ] && [ "$status" = 0 ]; then
  mkdir -p .build/tools
  swiftc -O scripts/readme-pictures.swift -o .build/tools/readme-pictures
  .build/tools/readme-pictures "$OUT/pictures" "$ROOT/docs/images" "$ROOT"
fi
exit "$status"
