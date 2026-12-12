#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
app="$PWD/.build/LocalizationQA.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" .cache/modules
cp Resources/Info.plist "$app/Contents/"
cp -R Resources/*.lproj "$app/Contents/Resources/"
swiftc -module-cache-path "$PWD/.cache/modules" Sources/AirScreen/Localization.swift Sources/AirScreenCore/Settings.swift Tests/LocalizationHarness/main.swift -o "$app/Contents/MacOS/AirSreen"
for language in en zh-Hans zh-Hant ja de ko fr es it pt ru tr pl; do
 "$app/Contents/MacOS/AirSreen" "$language" -AppleLanguages "($language)"
done
"$app/Contents/MacOS/AirSreen" en -AppleLanguages '(ar)'
"$app/Contents/MacOS/AirSreen" ja -AppleLanguages '(ar, ja, en)'
"$app/Contents/MacOS/AirSreen" zh-Hant -AppleLanguages '(zh-TW)'
"$app/Contents/MacOS/AirSreen" zh-Hans -AppleLanguages '(zh-CN)'
python3 Tests/test_localization.py
