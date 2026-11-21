#!/bin/bash
# Runs the unit tests (Swift Testing), and checks the web panel's scripts for syntax errors when Node is installed.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
# shellcheck source=scripts/sdk.sh
source "$ROOT/scripts/sdk.sh"

swift test ${SWIFT_TEST_FLAGS[@]+"${SWIFT_TEST_FLAGS[@]}"} "$@"

if command -v node >/dev/null 2>&1; then
  for f in web/js/*.js; do node --check "$f"; done
  echo "web/js: syntax OK"
fi
