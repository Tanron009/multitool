#!/usr/bin/env bash
# Builds a tiny FFmpeg (decoders only, LGPL) for iPhones into Vendor/ffmpeg. The player reads video files itself and only
# uses these decoders for what the iPhone can't decode: 10-bit H.264, VP9, MPEG-4 video, and FLAC/Opus/Vorbis/DTS audio.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="$PWD/Vendor/ffmpeg"
if [[ -f "$OUT/lib/libavcodec.a" && -f "$OUT/lib/libavutil.a" && -f "$OUT/include/libavcodec/avcodec.h" ]]; then
  echo "FFmpeg decoders already built."
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
git clone --depth 1 --branch n7.1.2 https://github.com/FFmpeg/FFmpeg.git "$WORK/src"

SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
FLAGS="-arch arm64 -miphoneos-version-min=16.0 -isysroot $SDK"
cd "$WORK/src"
./configure \
  --prefix="$OUT" \
  --enable-cross-compile --target-os=darwin --arch=arm64 \
  --cc="xcrun -sdk iphoneos clang" \
  --extra-cflags="$FLAGS -O3" \
  --extra-ldflags="$FLAGS" \
  --enable-static --disable-shared --enable-pic \
  --disable-programs --disable-doc --disable-debug --disable-autodetect --disable-network \
  --disable-avdevice --disable-avformat --disable-avfilter --disable-swscale --disable-swresample --disable-postproc \
  --disable-everything \
  --enable-pthreads \
  --enable-decoder=h264,hevc,vp9,vp8,mpeg4,flac,opus,vorbis,dca

make -j"$(sysctl -n hw.ncpu)"
make install
ls -l "$OUT/lib"
du -sh "$OUT/lib"
