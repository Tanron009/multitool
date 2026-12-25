#!/usr/bin/env bash
# Builds a tiny FFmpeg (decoders only, LGPL) for iPhones into Vendor/ffmpeg. The player reads video files itself and only
# uses these decoders for what the iPhone can't decode: 10-bit H.264, VP9, AV1, MPEG-4 video, and FLAC/Opus/Vorbis/DTS audio.
# AV1 is decoded by dav1d (BSD-2-Clause), which is built first and linked into the same folder.
set -euo pipefail
cd "$(dirname "$0")/.."

OUT="$PWD/Vendor/ffmpeg"
if [[ -f "$OUT/lib/libavcodec.a" && -f "$OUT/lib/libavutil.a" && -f "$OUT/lib/libdav1d.a" && -f "$OUT/include/libavcodec/avcodec.h" ]]; then
  echo "FFmpeg decoders already built."
  exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
FLAGS="-arch arm64 -miphoneos-version-min=16.0 -isysroot $SDK"

# ---- dav1d (AV1) -------------------------------------------------------------------------------------------------
# Needs meson + ninja, and FFmpeg finds dav1d through pkg-config.
if ! command -v meson >/dev/null || ! command -v ninja >/dev/null; then
  python3 -m pip install --user --quiet --break-system-packages meson ninja \
    || python3 -m pip install --user --quiet meson ninja \
    || brew install meson ninja
  export PATH="$(python3 -m site --user-base)/bin:$PATH"
fi
command -v pkg-config >/dev/null || brew install pkgconf
meson --version; ninja --version; pkg-config --version

git clone --depth 1 --branch 1.5.5 https://github.com/videolan/dav1d.git "$WORK/dav1d"
CLANG="$(xcrun --sdk iphoneos --find clang)"
AR="$(xcrun --sdk iphoneos --find ar)"
STRIP="$(xcrun --sdk iphoneos --find strip)"
cat > "$WORK/ios-arm64.ini" <<CROSS
[binaries]
c = ['$CLANG', '-arch', 'arm64', '-isysroot', '$SDK', '-miphoneos-version-min=16.0']
ar = '$AR'
strip = '$STRIP'

[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'

[properties]
needs_exe_wrapper = true
CROSS
meson setup "$WORK/dav1d-build" "$WORK/dav1d" --cross-file "$WORK/ios-arm64.ini" \
  --default-library=static --buildtype=release --prefix="$OUT" --libdir=lib \
  -Denable_tools=false -Denable_tests=false -Denable_examples=false
ninja -C "$WORK/dav1d-build"
ninja -C "$WORK/dav1d-build" install
ls -l "$OUT/lib/libdav1d.a" "$OUT/lib/pkgconfig/dav1d.pc"
export PKG_CONFIG_PATH="$OUT/lib/pkgconfig"

# ---- FFmpeg ------------------------------------------------------------------------------------------------------
git clone --depth 1 --branch n7.1.2 https://github.com/FFmpeg/FFmpeg.git "$WORK/src"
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
  --enable-libdav1d \
  --enable-decoder=h264,hevc,vp9,vp8,mpeg4,flac,opus,vorbis,dca,libdav1d

make -j"$(sysctl -n hw.ncpu)"
make install
ls -l "$OUT/lib"
du -sh "$OUT/lib"
