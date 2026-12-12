#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
src="$PWD/.cache/uxplay/lib"
crypto="$PWD/.cache/prefix"
out="$PWD/.build/native"
mkdir -p "$out"
patchfile="$PWD/Engines/AirPlay/video-http.patch"
contextpatch="$PWD/Engines/AirPlay/media-context.patch"
if ! git -C "$src/.." apply --reverse --check "$contextpatch" 2>/dev/null; then
    if ! git -C "$src/.." apply --reverse --check "$patchfile" 2>/dev/null; then
        git -C "$src/.." apply "$patchfile"
    fi
    git -C "$src/.." apply "$contextpatch"
fi
files=()
for f in "$src"/*.c; do
    [[ "${f##*/}" == dnssd.c ]] || files+=("$f")
done
clang -O2 -mmacosx-version-min=13.0 -DPLIST_210 -DPLIST_230 -DNOHOLD \
    -I"$PWD/Engines/AirPlay" -I"$src" -I"$src/llhttp" -I"$src/playfair" -I"$crypto/include" \
    Engines/AirPlay/*.c "${files[@]}" "$src"/llhttp/*.c "$src"/playfair/*.c \
    "$crypto/lib/libplist-2.0.a" "$crypto/lib/libcrypto.a" -framework Security -framework CoreFoundation -o "$out/airplay-receiver"
