#!/bin/bash
# Builds OpenBeosound.app with the Swift toolchain alone: no Xcode project, no third-party tools.
#
#   scripts/build-app.sh            release build into .build/app/OpenBeosound.app
#   scripts/build-app.sh --debug    debug build (faster to compile)
#   scripts/build-app.sh --zip      also write .build/app/OpenBeosound-<version>.zip for a release
#
# Environment:
#   SIGN_IDENTITY      codesign identity (default "-", an ad-hoc signature)
#   UPDATE_FEED        release feed URL built into the app; with UPDATE_PUBLIC_KEY, turns updates on
#   UPDATE_PUBLIC_KEY  base64 Ed25519 public key that release archives must be signed with
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
# shellcheck source=scripts/sdk.sh
source "$ROOT/scripts/sdk.sh"

NAME="OpenBeosound"
BUNDLE_ID="com.openbeosound.app"
MIN_MACOS="14.0"
CONFIG="release"
ZIP=0
for arg in "$@"; do
  case "$arg" in
    --debug) CONFIG="debug" ;;
    --zip)   ZIP=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

VERSION="$(tr -d '[:space:]' < VERSION)"
BUILD_NUM="$(git rev-list --count HEAD 2>/dev/null || echo 0)"
COMMIT="$(git rev-parse --short HEAD 2>/dev/null || echo local)"
git diff --quiet HEAD 2>/dev/null || COMMIT="${COMMIT}+"
BUILT_AT="$(date -u '+%Y-%m-%d %H:%M UTC')"
echo "$NAME $VERSION build $BUILD_NUM ($COMMIT) · $BUILT_AT"

# — compile ————————————————————————————————————————————————————————————
swift build -c "$CONFIG" --product "$NAME"
BIN="$(swift build -c "$CONFIG" --show-bin-path)/$NAME"

# — icons: regenerated only when the generator is newer than the icon ———————————————
if [ ! -f Resources/AppIcon.icns ] || [ scripts/make-icon.swift -nt Resources/AppIcon.icns ]; then
  echo "  regenerating icons"
  mkdir -p .build/tools
  swiftc -O scripts/make-icon.swift -o .build/tools/make-icon
  .build/tools/make-icon Resources >/dev/null
fi

# — bundle ——————————————————————————————————————————————————————————————
OUT="$ROOT/.build/app"
APP="$OUT/$NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/web"
cp "$BIN" "$APP/Contents/MacOS/$NAME"
cp Resources/AppIcon.icns Resources/MenuBarIcon.png Resources/MenuBarIcon@2x.png Resources/Logo256.png \
   "$APP/Contents/Resources/"
cp CHANGELOG.md "$APP/Contents/Resources/"
# The panel, without generated test clips. Its fonts double as the native UI fonts (ATSApplicationFontsPath).
rsync -a --exclude static --exclude .DS_Store web/ "$APP/Contents/Resources/web/"

UPDATE_KEYS=""
if [ -n "${UPDATE_FEED:-}" ] && [ -n "${UPDATE_PUBLIC_KEY:-}" ]; then
  UPDATE_KEYS="  <key>OBSUpdateFeed</key><string>$UPDATE_FEED</string>
  <key>OBSUpdatePublicKey</key><string>$UPDATE_PUBLIC_KEY</string>"
fi

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>$NAME</string>
  <key>CFBundleDisplayName</key><string>$NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>$NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD_NUM</string>
  <key>OBSCommit</key><string>$COMMIT</string>
  <key>OBSBuiltAt</key><string>$BUILT_AT</string>
$UPDATE_KEYS
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>ATSApplicationFontsPath</key><string>web/fonts</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_MACOS</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.music</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Open source under the MIT License. Not affiliated with Bang &amp; Olufsen.</string>
  <!-- The speakers speak plain HTTP on the local network; there is no https to use instead. -->
  <key>NSAppTransportSecurity</key>
  <dict><key>NSAllowsLocalNetworking</key><true/><key>NSAllowsArbitraryLoads</key><true/></dict>
  <key>NSLocalNetworkUsageDescription</key>
  <string>OpenBeosound finds and controls your Bang &amp; Olufsen speakers on this network.</string>
  <key>NSBonjourServices</key>
  <array><string>_bangolufsen._tcp</string></array>
  <key>NSSupportsSuddenTermination</key><false/>
</dict>
</plist>
PLIST
printf 'APPL????' > "$APP/Contents/PkgInfo"

# — sign —————————————————————————————————————————————————————————————————
IDENTITY="${SIGN_IDENTITY:--}"
if [ "$IDENTITY" = "-" ]; then
  codesign --force --sign - "$APP"
else
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
fi
codesign --verify --strict "$APP"
echo "built $APP ($(du -sh "$APP" | cut -f1), signature: ${IDENTITY/-/ad-hoc})"

if [ "$ZIP" = 1 ]; then
  ARCHIVE="$OUT/$NAME-$VERSION.zip"
  rm -f "$ARCHIVE"
  /usr/bin/ditto -c -k --keepParent "$APP" "$ARCHIVE"
  echo "packaged $ARCHIVE"
fi
