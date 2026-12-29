#!/bin/bash
# Builds build/Bosun.app. Signs with Developer ID when available so that
# Accessibility / audio permissions survive rebuilds.
set -euo pipefail
cd "$(dirname "$0")"
CONFIG="${BOSUN_CONFIG:-release}"
swift build -c "$CONFIG" --product Bosun
swift build -c "$CONFIG" --product BosunHelper
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
BIN="$BIN_DIR/Bosun"
APP=build/Bosun.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Library/LaunchDaemons"
cp "$BIN" "$APP/Contents/MacOS/Bosun"
cp "$BIN_DIR/BosunHelper" "$APP/Contents/MacOS/BosunHelper"
cp Resources/local.jinqiu.Bosun.helper.plist "$APP/Contents/Library/LaunchDaemons/"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp -R Resources/en.lproj "$APP/Contents/Resources/"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
IDENTITY="${BOSUN_SIGN_IDENTITY-$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/{print $2; exit}')}"
SIGN=("${IDENTITY:--}")
# The root helper gets its own identity: Bosun only talks to a helper signed as
# local.jinqiu.Bosun.helper, and the helper only to local.jinqiu.Bosun.
codesign --force --sign "${SIGN[0]}" --timestamp=none --options runtime \
    --identifier local.jinqiu.Bosun.helper "$APP/Contents/MacOS/BosunHelper"
codesign --force --sign "${SIGN[0]}" --timestamp=none "$APP"
codesign --verify --strict "$APP"
echo "Built: $PWD/$APP"
