#!/bin/bash
# Runs the unit tests (Swift Testing), then loads the full panel's scripts in page order to catch syntax
# errors and names used before the script that declares them has loaded, and checks what a few of their
# functions compute (scripts/check-web.js). Last, checks that the panel's markup holds no inline script.
#
#   scripts/test.sh                                all tests, then the panel checks
#   scripts/test.sh --filter SpeakerAddressTests   arguments go to swift test; the panel checks still run
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
case "${1:-}" in -h|--help) sed -n '2,/^[^#]/s/^# \{0,1\}//p' "$ROOT/scripts/test.sh"; exit 0 ;; esac

# Swift Testing's macros live in a subfolder the package manager does not search on its own when the
# Command Line Tools are the only toolchain.
SWIFT_TEST_FLAGS=()
plugins="$(dirname "$(xcrun --find swiftc)")/../lib/swift/host/plugins/testing"
if [[ "$(xcode-select -p)" == *CommandLineTools* ]] && [ -d "$plugins" ]; then
  SWIFT_TEST_FLAGS=(-Xswiftc -plugin-path -Xswiftc "$(cd "$plugins" && pwd)")
fi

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

# The page's Content-Security-Policy (PanelBridge.contentSecurityPolicy) runs only the panel's own script files:
# an event handler written into the markup, a <script> without src or a javascript: address would never run.
inline="$(grep -nE '<[a-zA-Z][^<>]*[[:space:]]on[a-z]+[[:space:]]*=|javascript:' web/index.html web/js/*.js || true
          grep -noE '<script[^>]*>' web/index.html | grep -v 'src=' || true)"
if [ -n "$inline" ]; then
  echo "$inline" >&2
  echo "error: script in the full panel's markup does not run under its Content-Security-Policy; set handlers from a script" >&2
  exit 1
fi
echo "web: no inline script in the markup"
