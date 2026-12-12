#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/bootstrap-airplay.sh
Scripts/build-airplay.sh
Scripts/build-download.sh
Scripts/build-app.sh
Scripts/assemble.sh

# Universal DMG cross-build currently uses the Intel build host.
if [[ "$(uname -m)" == x86_64 ]]; then
    Scripts/build-arm-engines.sh
    AIRSCREEN_ARCH=arm64 AIRSCREEN_BUILD_DIR="$PWD/.build/arm64" Scripts/build-app.sh
    Scripts/package-universal.sh
fi
