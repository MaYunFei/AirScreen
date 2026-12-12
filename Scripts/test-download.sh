#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/native .cache/modules
swiftc -module-cache-path "$PWD/.cache/modules" Sources/AirScreen/Localization.swift Sources/AirScreen/DebugLog.swift Sources/AirScreen/AppPresence.swift Sources/AirScreen/MediaHTTP.swift Sources/AirScreen/MediaDownload.swift Sources/AirScreen/DownloadManager.swift Tests/DownloadHarness/main.swift -framework AppKit -o .build/native/download-test
python3 Tests/test_download.py .build/native/download-test .build/native/media-save
