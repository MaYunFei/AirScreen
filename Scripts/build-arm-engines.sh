#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"; cache="$root/.cache/arm64"; prefix="$cache/prefix"; out="$root/.build/arm64"
mkdir -p "$cache" "$prefix" "$out"
export MACOSX_DEPLOYMENT_TARGET=13.0
if [[ ! -f "$prefix/lib/libcrypto.a" ]]; then
 mkdir -p "$cache/openssl"
 tar -xzf .cache/openssl.tgz -C "$cache/openssl" --strip-components=1
 (cd "$cache/openssl" && CC='clang -arch arm64' ./Configure darwin64-arm64-cc no-shared no-tests no-apps no-docs -mmacosx-version-min=13.0 --prefix="$prefix" && make -j6 build_libs && make install_dev)
fi
if [[ ! -f "$prefix/lib/libplist-2.0.a" ]]; then
 mkdir -p "$cache/libplist"
 tar -xjf .cache/libplist-2.7.0.tar.bz2 -C "$cache/libplist" --strip-components=1
 (cd "$cache/libplist" && CC='clang -arch arm64' CFLAGS='-mmacosx-version-min=13.0' LDFLAGS='-arch arm64 -mmacosx-version-min=13.0' ./configure --host=aarch64-apple-darwin --build=x86_64-apple-darwin --prefix="$prefix" --enable-static --disable-shared --without-cython --without-tools && make -j6 && make install)
fi
src="$root/.cache/uxplay/lib"
files=(); for file in "$src"/*.c; do [[ "${file##*/}" == dnssd.c ]] || files+=("$file"); done
clang -arch arm64 -O2 -mmacosx-version-min=13.0 -DPLIST_210 -DPLIST_230 -DNOHOLD \
 -I"$root/Engines/AirPlay" -I"$src" -I"$src/llhttp" -I"$src/playfair" -I"$prefix/include" \
 Engines/AirPlay/*.c "${files[@]}" "$src"/llhttp/*.c "$src"/playfair/*.c \
 "$prefix/lib/libplist-2.0.a" "$prefix/lib/libcrypto.a" -framework Security -framework CoreFoundation -o "$out/airplay-receiver"
mkdir -p "$cache/ffmpeg"
if [[ ! -f "$cache/ffmpeg/configure" ]]; then tar -xf .cache/ffmpeg-8.1.3.tar.xz -C "$cache/ffmpeg" --strip-components=1; fi
(cd "$cache/ffmpeg"
 if [[ ! -f ffbuild/config.mak ]]; then
 ./configure --enable-cross-compile --arch=aarch64 --target-os=darwin --cc=clang --extra-cflags='-arch arm64 -mmacosx-version-min=13.0' --extra-ldflags='-arch arm64 -mmacosx-version-min=13.0' \
 --disable-everything --disable-programs --enable-ffmpeg --disable-autodetect --disable-doc --disable-debug --disable-asm \
 --enable-network --enable-securetransport --enable-protocol=file,http,https,tcp,tls,crypto \
 --enable-demuxer=hls,mov,mpegts,aac,mp3,flv,live_flv --enable-muxer=mp4,hls,mpegts --enable-parser=h264,hevc,aac,mpegaudio \
 --enable-bsf=aac_adtstoasc,extract_extradata,h264_mp4toannexb,hevc_mp4toannexb --enable-decoder=h264,hevc,aac,mp3 --enable-encoder=aac --enable-filter=null,anull,aresample,aformat
 fi
 make -j6 ffmpeg
 cp ffmpeg "$out/media-save"
)
lipo -archs "$out/airplay-receiver"
lipo -archs "$out/media-save"
