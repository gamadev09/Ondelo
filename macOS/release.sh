#!/bin/bash
# Builds Sonora for Apple silicon and Intel and packs it into build/Sonora-<version>.dmg.
#
#   ./release.sh
#
# The window's look is in dmg-design/. Needs the internet, to fetch dmgbuild.
#
# As is, the app is signed for this Mac only ("ad hoc"), and other Macs will
# refuse it until it's allowed in System Settings › Privacy & Security.
# To sign and notarize it for everyone, with a paid Apple Developer account:
#
#   xcrun notarytool store-credentials sonora     # once; keeps the login in your Keychain
#   SIGN_IDENTITY="Developer ID Application: Name (TEAMID)" NOTARY_PROFILE=sonora ./release.sh
set -euo pipefail
cd "$(dirname "$0")"

identity="${SIGN_IDENTITY:--}"
out="$PWD/build"
rm -rf "$out"
mkdir -p "$out/dmg"

echo "Building…"
xcodebuild -project Sonora.xcodeproj -scheme Sonora -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath "$out/derived" build \
    > "$out/build.log" 2>&1 || { grep -E 'error:' "$out/build.log"; exit 1; }

app="$out/dmg/Sonora.app"
ditto "$out/derived/Build/Products/Release/Sonora.app" "$app"
lipo "$app/Contents/MacOS/Sonora" -verify_arch arm64 x86_64

timestamp=$([ "$identity" = "-" ] && echo --timestamp=none || echo --timestamp)
codesign --force --options runtime $timestamp --entitlements Sonora.entitlements --sign "$identity" "$app"
codesign --verify --deep --strict "$app"

version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist")
dmg="$out/Sonora-$version.dmg"
python3 -m venv "$out/tools"
"$out/tools/bin/pip" install --quiet --disable-pip-version-check dmgbuild==1.6.5
"$out/tools/bin/dmgbuild" -s dmg-design/settings.py -D app="$app" -D icon="$PWD/dmg-design/disk.icns" \
    -D background="$PWD/dmg-design/background.png" Sonora "$dmg" > "$out/dmg.log"

if [ "$identity" != "-" ]; then
    codesign --timestamp --sign "$identity" "$dmg"
    if [ -n "${NOTARY_PROFILE:-}" ]; then
        xcrun notarytool submit "$dmg" --keychain-profile "$NOTARY_PROFILE" --wait
        xcrun stapler staple "$dmg"
    fi
fi

rm -rf "$out/derived" "$out/dmg" "$out/tools"
echo "$dmg"
