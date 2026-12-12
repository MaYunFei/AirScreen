#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swiftc -module-cache-path "$PWD/.cache/modules" Sources/AirScreen/Localization.swift Sources/AirScreen/DebugLog.swift Sources/AirScreen/AppPresence.swift Sources/AirScreen/MediaHTTP.swift Sources/AirScreen/MediaDownload.swift Sources/AirScreen/DownloadManager.swift Tests/DownloadLifecycleHarness/main.swift -framework AppKit -o .build/native/download-lifecycle-test
python3 Tests/test_download_lifecycle.py .build/native/download-lifecycle-test .build/native/media-save
