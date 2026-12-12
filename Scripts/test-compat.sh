#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/native .cache/modules
swiftc -O -module-cache-path "$PWD/.cache/modules" Sources/AirScreen/Localization.swift Sources/AirScreen/DebugLog.swift Sources/AirScreen/AppPresence.swift Sources/AirScreen/MediaHTTP.swift \
    Sources/AirScreen/HLSPlaylistRelay.swift Tests/MediaCompatHarness/main.swift -o .build/native/media-compat-test
.build/native/media-compat-test --unit
python3 Tests/test_media_compat.py "${1:-dist/AirSreen.app}"
