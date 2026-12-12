#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/native .cache/modules
swiftc -module-cache-path "$PWD/.cache/modules" Sources/AirScreen/Localization.swift Sources/AirScreen/DebugLog.swift Tests/DebugHarness/main.swift -o .build/native/debug-test
.build/native/debug-test
