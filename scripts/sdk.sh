# Sourced by the build and test scripts. Picks an SDK that this toolchain can compile SwiftUI with.
#
# The macOS 27 SDK declares SwiftUI's @State as a macro whose implementation (SwiftUIMacros) ships
# only with Xcode. With the Command Line Tools alone every @State then fails to expand. If the default
# SDK cannot compile a one-line @State view, use the newest installed SDK that can.

if [ -z "${SDKROOT:-}" ]; then
  _default_sdk="$(xcrun --show-sdk-path)"
  _probe_dir="$(mktemp -d -t obs-sdk-probe)"
  _probe="$_probe_dir/probe.swift"
  printf 'import SwiftUI\nstruct P: View { @State var x = 0; var body: some View { Text("\\(x)") } }\n' > "$_probe"
  _sdk_ok() { swiftc -typecheck -target arm64-apple-macos14.0 -sdk "$1" "$_probe" >/dev/null 2>"$_probe_dir/err"; }
  echo "checking the macOS SDK (the first run takes a minute or two)" >&2
  if _sdk_ok "$_default_sdk"; then
    SDKROOT="$_default_sdk"
  else
    while IFS= read -r _cand; do
      [ -L "$_cand" ] || [ "$_cand" -ef "$_default_sdk" ] && continue
      if _sdk_ok "$_cand"; then SDKROOT="$_cand"; break; fi
    done < <(ls -d "$(dirname "$_default_sdk")"/MacOSX[0-9]*.sdk 2>/dev/null | sort -rV)
    if [ -z "${SDKROOT:-}" ]; then
      cat "$_probe_dir/err" >&2
      rm -rf "$_probe_dir"
      echo "error: no installed macOS SDK can compile SwiftUI's @State with this toolchain; install Xcode" >&2
      exit 1
    fi
    echo "note: $(basename "$(cd "$_default_sdk" && pwd -P)") needs Xcode's SwiftUI macros; building with $(basename "$SDKROOT")" >&2
  fi
  rm -rf "$_probe_dir"
  unset -f _sdk_ok
  export SDKROOT
fi

# Swift Testing's macros live in a subfolder the package manager does not search on its own when the
# Command Line Tools are the only toolchain.
_testing_plugins="$(dirname "$(xcrun --find swiftc)")/../lib/swift/host/plugins/testing"
if [[ "$(xcode-select -p)" == *CommandLineTools* ]] && [ -d "$_testing_plugins" ]; then
  SWIFT_TEST_FLAGS=(-Xswiftc -plugin-path -Xswiftc "$(cd "$_testing_plugins" && pwd)")
else
  SWIFT_TEST_FLAGS=()
fi
