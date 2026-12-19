#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
cache="$PWD/.cache"
mkdir -p "$cache"
fetch() {
    local archive="$1" checksum="$2" url="$3"
    if [[ ! -f "$archive" ]]; then
        curl -fLsS --retry 2 "$url" -o "$archive.part"
        mv "$archive.part" "$archive"
    fi
    echo "$checksum  $archive" | shasum -a 256 -c -
}
fetch "$cache/uxplay.tgz" 3a1a754bc7ed4b0f72b6237aa4d769238b9c20a71b651bc3fe9ac679e2a67f18 https://codeload.github.com/FDH2/UxPlay/tar.gz/refs/tags/v1.73.6
fetch "$cache/openssl.tgz" bc7dc809d1842e4a9c190765d83fb6a88084c75c8b04b4c3c304a929d33a5108 https://codeload.github.com/openssl/openssl/tar.gz/refs/tags/openssl-3.6.2
fetch "$cache/libplist-2.7.0.tar.bz2" 7ac42301e896b1ebe3c654634780c82baa7cb70df8554e683ff89f7c2643eb8b https://github.com/libimobiledevice/libplist/releases/download/2.7.0/libplist-2.7.0.tar.bz2
mkdir -p "$cache/uxplay" "$cache/openssl" "$cache/prefix"
tar -xzf "$cache/uxplay.tgz" -C "$cache/uxplay" --strip-components=1
if [[ ! -f "$cache/prefix/lib/libcrypto.a" ]]; then
    tar -xzf "$cache/openssl.tgz" -C "$cache/openssl" --strip-components=1
    case "$(uname -m)" in
        arm64) target=darwin64-arm64-cc ;;
        x86_64) target=darwin64-x86_64-cc ;;
        *) exit 1 ;;
    esac
    (cd "$cache/openssl" && ./Configure "$target" no-shared no-tests no-apps no-docs -mmacosx-version-min=13.0 --prefix="$cache/prefix" && make -j6 build_libs && make install_dev)
fi
if [[ ! -f "$cache/prefix/lib/libplist-2.0.a" ]]; then
    mkdir -p "$cache/libplist"
    tar -xjf "$cache/libplist-2.7.0.tar.bz2" -C "$cache/libplist" --strip-components=1
    (cd "$cache/libplist" && export MACOSX_DEPLOYMENT_TARGET=13.0 && ./configure --prefix="$cache/prefix" --enable-static --disable-shared --without-cython --without-tools && make -j6 && make install)
fi

# VLCKit 3.6.0 binary package (LGPL-2.1) for the optional VLC playback engine.
fetch "$cache/VLCKit-3.6.0.tar.xz" 23f8f7bb0f8e0321393f51ad5da65ea37ecbc1e148ac2d97fd9f05073ec01075 \
    https://download.videolan.org/pub/cocoapods/prod/VLCKit-3.6.0-c73b779f-dd8bfdba.tar.xz
if [[ ! -d "$cache/vlckit/VLCKit - binary package" ]]; then
    mkdir -p "$cache/vlckit"
    tar -xJf "$cache/VLCKit-3.6.0.tar.xz" -C "$cache/vlckit"
fi
