#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=13.0
export CLANG_MODULE_CACHE_PATH="$PWD/.cache/modules"
arch="${AIRSCREEN_ARCH:-$(uname -m)}"
out="${AIRSCREEN_BUILD_DIR:-$PWD/.build/native}"
mkdir -p "$out" "$CLANG_MODULE_CACHE_PATH"
target="$arch-apple-macosx13.0"
swiftc -O -module-cache-path "$CLANG_MODULE_CACHE_PATH" -target "$target" -module-name AirScreenCore -emit-library -static -emit-module \
    -emit-module-path "$out/AirScreenCore.swiftmodule" Sources/AirScreenCore/*.swift -o "$out/libAirScreenCore.a"
clang -arch "$arch" -O2 -mmacosx-version-min=13.0 -fobjc-arc -fmodules -fmodules-cache-path="$CLANG_MODULE_CACHE_PATH" -I Sources/MediaSamples/include -c Sources/MediaSamples/MediaSamples.m -o "$out/MediaSamples.o"
VLCKIT_FW="$PWD/.cache/vlckit/VLCKit - binary package/VLCKit.xcframework/macos-arm64_x86_64"
swiftc -O -module-cache-path "$CLANG_MODULE_CACHE_PATH" -target "$target" -I "$out" -I Sources/MediaSamples/include -L "$out" -lAirScreenCore \
    Sources/AirScreen/*.swift "$out/MediaSamples.o" -framework CoreMedia -framework AudioToolbox \
    -framework AVFoundation -framework AppKit -framework ServiceManagement \
    -F "$VLCKIT_FW" -framework VLCKit -Xlinker -rpath -Xlinker @loader_path/../Frameworks -o "$out/AirSreen"
