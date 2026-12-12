#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build/native"
app="$PWD/.build/PlaybackUI.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/Engines"
cp Resources/Info.plist "$app/Contents/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
plutil -replace CFBundleIdentifier -string app.airsreen.playback.qa "$app/Contents/Info.plist"
cp .build/native/media-save "$app/Contents/Resources/Engines/"
files=()
for source in Sources/AirScreen/*.swift; do
    [[ "${source##*/}" == main.swift ]] || files+=("$source")
done
swiftc -module-cache-path "$PWD/.cache/modules" -I "$out" -L "$out" -lAirScreenCore -I Sources/MediaSamples/include \
    "${files[@]}" Tests/PlaybackUIHarness/main.swift "$out/MediaSamples.o" \
    -framework CoreMedia -framework AudioToolbox -framework AppKit -framework ServiceManagement -framework AVFoundation \
    -o "$app/Contents/MacOS/AirSreen"
codesign --force --sign - "$app/Contents/Resources/Engines/media-save"
codesign --force --sign - "$app"
