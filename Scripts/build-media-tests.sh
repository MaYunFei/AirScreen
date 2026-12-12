#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/build-app.sh
out="$PWD/.build/native"
swiftc -module-cache-path "$PWD/.cache/modules" -I "$out" -L "$out" -lAirScreenCore -I Sources/MediaSamples/include \
    Tests/MediaHarness/main.swift \
    "$out/MediaSamples.o"  \
    -framework CoreMedia -framework AudioToolbox -framework AVFoundation -o "$out/media-tests"
