#!/bin/bash
# Runs the unit tests (Swift Testing), then loads the full panel's scripts in page order to catch syntax
# errors and names used before the script that declares them has loaded, and checks what a few of their
# functions compute (scripts/check-web.js).
#
#   scripts/test.sh                                all tests, then the panel checks
#   scripts/test.sh --filter SpeakerAddressTests   arguments go to swift test; the panel checks still run
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
case "${1:-}" in -h|--help) sed -n '2,/^[^#]/s/^# \{0,1\}//p' "$ROOT/scripts/test.sh"; exit 0 ;; esac
# shellcheck source=scripts/sdk.sh
source "$ROOT/scripts/sdk.sh"

swift test ${SWIFT_TEST_FLAGS[@]+"${SWIFT_TEST_FLAGS[@]}"} "$@"

# The scripts, in the order web/index.html loads them.
scripts=()
while IFS= read -r src; do scripts+=("web$src"); done < <(sed -n 's|.*<script src="\(/js/[^"]*\)".*|\1|p' web/index.html)
[ "${#scripts[@]}" -gt 0 ] || { echo "error: no <script src=\"/js/…\"> found in web/index.html" >&2; exit 1; }

JSC=/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc
if [ -x "$JSC" ]; then
  "$JSC" scripts/check-web.js -- "${scripts[@]}"
  echo "web/js: ${#scripts[@]} scripts load in page order"
elif command -v node >/dev/null 2>&1; then
  for f in "${scripts[@]}"; do node --check "$f"; done
  echo "web/js: syntax OK (load order not checked: jsc not found)"
else
  echo "warning: neither jsc nor node found; web/js not checked" >&2
fi
