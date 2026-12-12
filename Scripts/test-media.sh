#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
Scripts/build-media-tests.sh
fixtures="$(mktemp -d "$PWD/.build/media.XXXXXX")"
python3 Tests/make_media.py "$fixtures"
.build/native/media-tests "$fixtures/frames.bin" "$fixtures/recording.mov"
