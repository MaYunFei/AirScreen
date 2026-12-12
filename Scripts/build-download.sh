#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"
archive="$root/.cache/ffmpeg-8.1.3.tar.xz"
mkdir -p .cache/ffmpeg-download .build/native
if [[ ! -f "$archive" ]]; then
    curl -fLsS --retry 2 https://ffmpeg.org/releases/ffmpeg-8.1.3.tar.xz -o "$archive.part"
    mv "$archive.part" "$archive"
fi
echo "7138d28c96d9d3e3af4ee3d8cad72741f8ffb40da90c1112235dea3ecd3178a3  $archive" | shasum -a 256 -c -
cd .cache/ffmpeg-download
if [[ ! -f configure ]]; then tar -xf "$archive" --strip-components=1; fi
if [[ ! -f ffbuild/airsreen-playback-v3 ]]; then
    export MACOSX_DEPLOYMENT_TARGET=13.0
    ./configure --disable-everything --disable-programs --enable-ffmpeg --disable-autodetect --disable-doc --disable-debug --disable-x86asm \
      --enable-network --enable-securetransport --enable-protocol=file,http,https,tcp,tls,crypto \
      --enable-demuxer=hls,mov,mpegts,aac,mp3,flv,live_flv --enable-muxer=mp4,hls,mpegts --enable-parser=h264,hevc,aac,mpegaudio \
      --enable-bsf=aac_adtstoasc,extract_extradata,h264_mp4toannexb,hevc_mp4toannexb --enable-decoder=h264,hevc,aac,mp3 --enable-encoder=aac --enable-filter=null,anull,aresample,aformat
    touch ffbuild/airsreen-playback-v3
fi
make -j6 ffmpeg
cp ffmpeg "$root/.build/native/media-save"
