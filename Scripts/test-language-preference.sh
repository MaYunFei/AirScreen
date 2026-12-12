#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d "$PWD/.build/language.XXXXXX")
app="$work/LanguageQA.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp Resources/Info.plist "$app/Contents/"
plutil -replace CFBundleIdentifier -string "app.airsreen.language.qa.$(uuidgen)" "$app/Contents/Info.plist"
cp -R Resources/*.lproj "$app/Contents/Resources/"
swiftc -module-cache-path "$PWD/.cache/modules" Sources/AirScreen/Localization.swift Tests/LanguagePreferenceHarness/main.swift -o "$app/Contents/MacOS/AirSreen"
for language in en zh-Hans zh-Hant ja de ko fr es it pt ru tr pl; do
 "$app/Contents/MacOS/AirSreen" set "$language" -AppleLanguages '(en)'
 "$app/Contents/MacOS/AirSreen" verify "$language"
done
"$app/Contents/MacOS/AirSreen" reset -AppleLanguages '(en)'
python3 Tests/test_localization.py
