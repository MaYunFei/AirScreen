#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist .build
work="$(mktemp -d "$PWD/.build/bundle.XXXXXX")"
app="$work/AirSreen.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Engines" "$app/Contents/Resources/Licenses"
cp Resources/Info.plist "$app/Contents/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
cp Resources/AirScreen.icns "$app/Contents/Resources/"
cp .build/native/AirSreen "$app/Contents/MacOS/"
cp .build/native/airplay-receiver .build/native/media-save "$app/Contents/Resources/Engines/"
cp -R Resources/DLNA "$app/Contents/Resources/"
cp Resources/LeanCast-LICENSE.txt "$app/Contents/Resources/Licenses/"
cp .cache/uxplay/LICENSE "$app/Contents/Resources/Licenses/UxPlay-GPL-3.txt"
cp .cache/uxplay/lib/playfair/LICENSE.md "$app/Contents/Resources/Licenses/PlayFair.txt"
cp .cache/uxplay/lib/llhttp/LICENSE-MIT "$app/Contents/Resources/Licenses/llhttp.txt"
cp .cache/openssl/LICENSE.txt "$app/Contents/Resources/Licenses/OpenSSL.txt"
cp .cache/libplist/COPYING.LESSER "$app/Contents/Resources/Licenses/libplist.txt"
cp .cache/libplist/libcnary/COPYING "$app/Contents/Resources/Licenses/libcnary.txt"
cp .cache/ffmpeg-download/COPYING.LGPLv2.1 "$app/Contents/Resources/Licenses/FFmpeg.txt"
mkdir -p "$app/Contents/Frameworks"
ditto "$PWD/.cache/vlckit/VLCKit - binary package/VLCKit.xcframework/macos-arm64_x86_64/VLCKit.framework" "$app/Contents/Frameworks/VLCKit.framework"
cp "$PWD/.cache/vlckit/VLCKit - binary package/COPYING.txt" "$app/Contents/Resources/Licenses/VLCKit-COPYING.txt"
for binary in "$app/Contents/MacOS/AirSreen" "$app"/Contents/Resources/Engines/*; do
    test "$(lipo -archs "$binary")" = "$(uname -m)"
    codesign --force --sign - "$binary"
done
codesign --force --sign - "$app/Contents/Frameworks/VLCKit.framework"
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
plutil -lint "$app/Contents/Info.plist"
archive="AirSreen-macOS-$(uname -m).zip"
ditto -c -k --keepParent "$app" "$work/$archive"
# Existing builds stay available while preparing and validating the replacement.
if [[ -d dist/AirSreen.app ]]; then mv dist/AirSreen.app "$work/previous.app"; fi
mv "$app" dist/AirSreen.app
mv "$work/$archive" "dist/$archive"
echo "Built $PWD/dist/$archive"
