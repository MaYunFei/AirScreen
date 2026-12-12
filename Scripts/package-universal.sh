#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
work=$(mktemp -d "$PWD/.build/universal.XXXXXX")
app="$work/AirSreen.app"
ditto dist/AirSreen.app "$app"
for pair in 'AirSreen:Contents/MacOS/AirSreen' 'airplay-receiver:Contents/Resources/Engines/airplay-receiver' 'media-save:Contents/Resources/Engines/media-save'; do
 name=${pair%%:*}; path=${pair#*:}
 lipo -create ".build/native/$name" ".build/arm64/$name" -output "$app/$path"
 lipo "$app/$path" -verify_arch x86_64 arm64
 codesign --force --sign - "$app/$path"
done
codesign --force --sign - "$app"
codesign --verify --strict --deep "$app"
ln -s /Applications "$work/Applications"
hdiutil create -volname "AirScreen $version" -srcfolder "$work" -format UDZO -ov "dist/AirScreen.$version.dmg"
hdiutil verify "dist/AirScreen.$version.dmg"
ditto "$app" dist/AirSreen.app
shasum -a 256 "dist/AirScreen.$version.dmg"
