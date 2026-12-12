#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/.build/native"
work="$(mktemp -d "$PWD/.build/gui.XXXXXX")"
app="$work/AirScreen QA.app"
ditto dist/AirSreen.app "$app"
plutil -replace CFBundleIdentifier -string "app.airscreen.qa.$(uuidgen)" "$app/Contents/Info.plist"
plutil -replace CFBundleDisplayName -string 'AirScreen QA' "$app/Contents/Info.plist"
files=()
for source in Sources/AirScreen/*.swift; do
    [[ "${source##*/}" == main.swift ]] || files+=("$source")
done
swiftc -module-cache-path "$PWD/.cache/modules" -I "$out" -L "$out" -lAirScreenCore -I Sources/MediaSamples/include \
    "${files[@]}" Tests/AppHarness/main.swift "$out/MediaSamples.o"  \
    -framework CoreMedia -framework AudioToolbox -framework AppKit -framework ServiceManagement -framework AVFoundation \
    -o "$app/Contents/MacOS/AirSreen"
codesign --force --sign - "$app"
for language in ${AIRSCREEN_TEST_LANGUAGE:-zh-Hans}; do
    AIRSCREEN_DATA_DIRECTORY="$work/data-$language" "$app/Contents/MacOS/AirSreen" -AppleLanguages "($language)"
done
