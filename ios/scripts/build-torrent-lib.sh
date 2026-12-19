#!/usr/bin/env bash
# Builds the torrent engine for iPhone: OpenSSL + libtorrent + our TorrentCore.cpp, merged into one static library:
#   ios/Vendor/torrent/lib/libtorrent_all.a
# Needs a Mac with Xcode and cmake (GitHub's macOS runners have both). Takes roughly 10 minutes; the CI caches the result.
# Set TORRENT_TARGET=host to build for this machine instead (a quick check that the CMake setup works).
set -euo pipefail

IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$IOS_DIR/Vendor/torrent"
WORK="${TORRENT_WORK:-$IOS_DIR/.torrent-build}"
TARGET="${TORRENT_TARGET:-ios}"

LT_VER=2.0.10      # the version the loopback test (ios/Torrent/tests) was run against
BOOST_VER=1.83.0
SSL_VER=3.0.16
MIN_IOS=16.0
JOBS="$( (sysctl -n hw.ncpu 2>/dev/null || nproc) | head -1 )"

# Rebuild only when this script or the engine source changed.
STAMP="$( (cat "$0" "$IOS_DIR"/Torrent/TorrentCore.cpp "$IOS_DIR"/Torrent/TorrentCore.hpp "$IOS_DIR"/Torrent/cmake/CMakeLists.txt "$IOS_DIR"/Torrent/cmake/boost-shim/BoostConfig.cmake) | (shasum -a 256 2>/dev/null || sha256sum) | cut -c1-16 )"
if [[ -f "$OUT/lib/libtorrent_all.a" && "$(cat "$OUT/stamp" 2>/dev/null || true)" == "$STAMP" ]]; then
  echo "Torrent engine already built ($STAMP)."
  exit 0
fi

mkdir -p "$WORK" "$OUT/lib"
cd "$WORK"
fetch() { # url file
  [[ -s "$2" ]] || curl -fL --retry 5 --retry-delay 3 -o "$2" "$1"
}

echo "== Boost headers"
fetch "https://github.com/boostorg/boost/releases/download/boost-$BOOST_VER/boost-$BOOST_VER.tar.gz" boost.tgz
if [[ ! -d "boost-$BOOST_VER/boost" ]]; then
  tar xzf boost.tgz
  # The source release keeps headers inside each library; this links them together into boost/.
  (cd "boost-$BOOST_VER" && ./bootstrap.sh >/dev/null && ./b2 headers >/dev/null)
fi
[[ -f "boost-$BOOST_VER/boost/version.hpp" ]] || { echo "Boost headers are missing"; exit 1; }

echo "== libtorrent source"
fetch "https://github.com/arvidn/libtorrent/releases/download/v$LT_VER/libtorrent-rasterbar-$LT_VER.tar.gz" lt.tgz
[[ -d "libtorrent-rasterbar-$LT_VER" ]] || tar xzf lt.tgz

COMMON=(
  -DCMAKE_BUILD_TYPE=Release
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5
  -DBUILD_SHARED_LIBS=OFF -Dstatic_runtime=OFF
  -Dbuild_tests=OFF -Dbuild_examples=OFF -Dbuild_tools=OFF -Dpython-bindings=OFF
  -DLT_SOURCE_DIR="$WORK/libtorrent-rasterbar-$LT_VER"
  -DBoost_DIR="$IOS_DIR/Torrent/cmake/boost-shim"
  -DBOOST_HEADERS_DIR="$WORK/boost-$BOOST_VER"
)

SSL_PREFIX="$WORK/openssl-install"
if [[ "$TARGET" == "ios" ]]; then
  echo "== OpenSSL $SSL_VER for iPhone"
  fetch "https://github.com/openssl/openssl/releases/download/openssl-$SSL_VER/openssl-$SSL_VER.tar.gz" openssl.tgz
  if [[ ! -f "$SSL_PREFIX/lib/libcrypto.a" ]]; then
    rm -rf "openssl-$SSL_VER"; tar xzf openssl.tgz
    (cd "openssl-$SSL_VER" && ./Configure ios64-xcrun no-shared no-tests no-ui-console no-async \
        "-mios-version-min=$MIN_IOS" --prefix="$SSL_PREFIX" --openssldir="$SSL_PREFIX/ssl" >/dev/null \
      && make -j"$JOBS" build_libs >/dev/null && make install_dev >/dev/null)
  fi
  PLATFORM=(
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos -DCMAKE_OSX_ARCHITECTURES=arm64
    -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN_IOS"
    -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY
    -DCMAKE_HAVE_LIBC_PTHREAD=1
  )
else
  SSL_PREFIX=/usr
  PLATFORM=()
fi
SSL=(
  -DOPENSSL_ROOT_DIR="$SSL_PREFIX"
)
if [[ "$TARGET" == "ios" ]]; then
  SSL+=(-DOPENSSL_INCLUDE_DIR="$SSL_PREFIX/include" -DOPENSSL_CRYPTO_LIBRARY="$SSL_PREFIX/lib/libcrypto.a" -DOPENSSL_SSL_LIBRARY="$SSL_PREFIX/lib/libssl.a")
fi

echo "== libtorrent + TorrentCore ($TARGET)"
rm -rf build
cmake -S "$IOS_DIR/Torrent/cmake" -B build "${COMMON[@]}" ${PLATFORM[@]+"${PLATFORM[@]}"} "${SSL[@]}"
cmake --build build --target torrentcore -j"$JOBS"

CORE="$(find build -name libtorrentcore.a | head -1)"
LT="$(find build -name 'libtorrent-rasterbar.a' | head -1)"
[[ -n "$CORE" && -n "$LT" ]] || { echo "Build finished but the libraries were not found."; exit 1; }

echo "== merging into one library"
if [[ "$TARGET" == "ios" ]]; then
  rm -f "$OUT/lib/libtorrent_all.a"
  libtool -static -o "$OUT/lib/libtorrent_all.a" "$CORE" "$LT" "$SSL_PREFIX/lib/libssl.a" "$SSL_PREFIX/lib/libcrypto.a"
else
  cp "$CORE" "$OUT/lib/libtorrentcore-host.a"; cp "$LT" "$OUT/lib/libtorrent-rasterbar-host.a"
  touch "$OUT/lib/libtorrent_all.a"
fi
echo "$STAMP" > "$OUT/stamp"
ls -la "$OUT/lib"
echo "Done."
