#!/bin/sh
# Build a universal Usage Bar.app. Set INSTALL=0 to leave it in build/ only.
set -eu
cd "$(dirname "$0")"

APP="Usage Bar.app"
EXECUTABLE="UsageBar"
BUILD="${BUILD_DIR:-build}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/usage-bar-clang-cache}"
export SWIFT_MODULE_CACHE_PATH="${SWIFT_MODULE_CACHE_PATH:-${TMPDIR:-/tmp}/usage-bar-swift-cache}"

[ -d vendor/Sparkle.framework ] || ./fetch-sparkle.sh

rm -rf "$BUILD"
mkdir -p "$BUILD/$APP/Contents/MacOS"
mkdir -p "$BUILD/$APP/Contents/Resources"
mkdir -p "$BUILD/$APP/Contents/Frameworks"
cp Info.plist "$BUILD/$APP/Contents/Info.plist"
# Local builds never auto-check for updates: their build number is lower than any
# published release, so Sparkle would offer to replace them with an older build.
# release.sh sets DEV_BUILD=0.
if [ "${DEV_BUILD:-1}" = "1" ]; then
  PLIST="$BUILD/$APP/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :SUEnableAutomaticChecks false" "$PLIST"
  DEV_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")-dev"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $DEV_VERSION" "$PLIST"
fi
cp assets/claude.png assets/openai.png assets/codex.png assets/antigravity.png assets/claude-color.png assets/codex-color.png assets/antigravity-color.png "$BUILD/$APP/Contents/Resources/"
cp assets/AppIcon.icns "$BUILD/$APP/Contents/Resources/AppIcon.icns"
cp bin/claude-account "$BUILD/$APP/Contents/Resources/claude-account"
cp -R vendor/Sparkle.framework "$BUILD/$APP/Contents/Frameworks/"
chmod +x "$BUILD/$APP/Contents/Resources/claude-account"

# Apple silicon only.
xcrun swiftc -O -target arm64-apple-macos13.0 Sources/*.swift \
  -F vendor -framework Sparkle \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks \
  -o "$BUILD/$APP/Contents/MacOS/$EXECUTABLE"
xattr -cr "$BUILD/$APP"

FRAMEWORK="$BUILD/$APP/Contents/Frameworks/Sparkle.framework"
FRAMEWORK_VERSION="$FRAMEWORK/Versions/B"
if [ "$SIGN_IDENTITY" = "-" ]; then
  sign() { codesign --force --sign - "$1"; }
else
  sign() { codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$1"; }
fi
for item in \
  "$FRAMEWORK_VERSION/XPCServices/Installer.xpc" \
  "$FRAMEWORK_VERSION/XPCServices/Downloader.xpc" \
  "$FRAMEWORK_VERSION/Autoupdate" \
  "$FRAMEWORK_VERSION/Updater.app"; do
  [ ! -e "$item" ] || sign "$item"
done
sign "$FRAMEWORK"
sign "$BUILD/$APP"

if [ "${INSTALL:-1}" = "1" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/$APP"
  rm -rf "$HOME/Applications/Claude Usage.app"
  cp -R "$BUILD/$APP" "$HOME/Applications/$APP"
  echo "Installed: ~/Applications/$APP"
else
  echo "Built: $BUILD/$APP"
fi
