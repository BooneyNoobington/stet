#!/bin/bash
# Builds libgit2 for Zadur mobile (spike): iOS devices (arm64) and the simulator (arm64, x86_64),
# with SSH through libssh2 + mbedTLS and HTTPS through Apple's SecureTransport.
# Result: ZadurMobile/Vendor/libgit2.xcframework, one static library (libgit2, libssh2, mbedTLS
# merged) plus libgit2's headers and a module map (`import Clibgit2`). Not checked in; rerun this.
#
#   scripts/build-libgit2-ios.sh
#
# Needs cmake (brew install cmake). Sources come from the projects' GitHub releases, pinned by
# SHA-256, and are cached in build/libgit2-ios/downloads.
#
# Licences: libgit2 GPL-2.0 with the linking exception; libssh2 BSD-3-Clause; mbedTLS
# Apache-2.0 OR GPL-2.0-or-later. All may be linked into a GPL-3.0 app in the App Store.
set -euo pipefail

LIBGIT2_VERSION=1.9.7
LIBGIT2_SHA256=1a4fbe7589e814777ae76b64734ad80f4ecad22cd33a22682a2aaea4ae5375e7
LIBSSH2_VERSION=1.11.1
LIBSSH2_SHA256=d9ec76cbe34db98eec3539fe2c899d26b0c837cb3eb466a56b0f109cabf658f7
MBEDTLS_VERSION=3.6.8
MBEDTLS_SHA256=bc54b818e87f49c0b3281dd85d24adaede0e63b4e822e3fbd49c005a38b9595b
IOS_MIN=17.0

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/build/libgit2-ios"
OUT="$ROOT/ZadurMobile/Vendor/libgit2.xcframework"
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
command -v cmake >/dev/null || { echo "cmake fehlt (brew install cmake)"; exit 1; }
JOBS=$(sysctl -n hw.ncpu)

fetch() {  # url file sha256
  local file="$WORK/downloads/$2"
  mkdir -p "$WORK/downloads"
  [ -f "$file" ] || curl -sSLf -o "$file" "$1"
  echo "$3  $file" | shasum -a 256 -c --quiet
}
fetch "https://github.com/libgit2/libgit2/archive/refs/tags/v$LIBGIT2_VERSION.tar.gz" "libgit2-$LIBGIT2_VERSION.tar.gz" "$LIBGIT2_SHA256"
fetch "https://github.com/libssh2/libssh2/releases/download/libssh2-$LIBSSH2_VERSION/libssh2-$LIBSSH2_VERSION.tar.gz" "libssh2-$LIBSSH2_VERSION.tar.gz" "$LIBSSH2_SHA256"
fetch "https://github.com/Mbed-TLS/mbedtls/releases/download/mbedtls-$MBEDTLS_VERSION/mbedtls-$MBEDTLS_VERSION.tar.bz2" "mbedtls-$MBEDTLS_VERSION.tar.bz2" "$MBEDTLS_SHA256"

rm -rf "$WORK/src" && mkdir -p "$WORK/src"
for f in "$WORK"/downloads/*-"$LIBGIT2_VERSION".tar.gz "$WORK"/downloads/libssh2-"$LIBSSH2_VERSION".tar.gz "$WORK"/downloads/mbedtls-"$MBEDTLS_VERSION".tar.bz2; do
  tar -xf "$f" -C "$WORK/src"
done

# build <sdk> <archs>: one install prefix per SDK with all three libraries.
build() {
  local sdk=$1 archs=$2
  local prefix="$WORK/install/$sdk" b="$WORK/cmake/$sdk"
  rm -rf "$prefix" "$b"
  local common=(
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT="$sdk" -DCMAKE_OSX_ARCHITECTURES="$archs"
    -DCMAKE_OSX_DEPLOYMENT_TARGET=$IOS_MIN -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_PREFIX_PATH="$prefix"
    -DBUILD_SHARED_LIBS=OFF -DCMAKE_POSITION_INDEPENDENT_CODE=ON
  )

  echo "▸ mbedTLS $MBEDTLS_VERSION ($sdk)"
  cmake -S "$WORK/src/mbedtls-$MBEDTLS_VERSION" -B "$b/mbedtls" "${common[@]}" \
    -DENABLE_PROGRAMS=OFF -DENABLE_TESTING=OFF -DGEN_FILES=OFF \
    -DUSE_STATIC_MBEDTLS_LIBRARY=ON -DUSE_SHARED_MBEDTLS_LIBRARY=OFF >/dev/null
  cmake --build "$b/mbedtls" -j "$JOBS" --target install >/dev/null

  echo "▸ libssh2 $LIBSSH2_VERSION ($sdk)"
  cmake -S "$WORK/src/libssh2-$LIBSSH2_VERSION" -B "$b/libssh2" "${common[@]}" \
    -DCRYPTO_BACKEND=mbedTLS \
    -DMBEDTLS_INCLUDE_DIR="$prefix/include" \
    -DMBEDCRYPTO_LIBRARY="$prefix/lib/libmbedcrypto.a" \
    -DBUILD_STATIC_LIBS=ON -DBUILD_EXAMPLES=OFF -DBUILD_TESTING=OFF \
    -DENABLE_ZLIB_COMPRESSION=OFF -DLIBSSH2_NO_DEPRECATED=ON >/dev/null
  cmake --build "$b/libssh2" -j "$JOBS" --target install >/dev/null

  echo "▸ libgit2 $LIBGIT2_VERSION ($sdk)"
  # HAVE_LIBSSH2_MEMORY_CREDENTIALS: cmake's link test can't see mbedTLS behind the static
  # libssh2 and would turn off keys-from-memory, which iOS needs (keys live in the keychain).
  cmake -S "$WORK/src/libgit2-$LIBGIT2_VERSION" -B "$b/libgit2" "${common[@]}" \
    -DBUILD_TESTS=OFF -DBUILD_CLI=OFF -DBUILD_EXAMPLES=OFF -DBUILD_FUZZERS=OFF \
    -DUSE_SSH=libssh2 -DLIBSSH2_INCLUDE_DIR="$prefix/include" -DLIBSSH2_LIBRARY="$prefix/lib/libssh2.a" \
    -DHAVE_LIBSSH2_MEMORY_CREDENTIALS=ON \
    -DUSE_HTTPS=SecureTransport -DUSE_SHA1=CollisionDetection -DUSE_SHA256=Builtin \
    -DUSE_BUNDLED_ZLIB=ON -DREGEX_BACKEND=builtin -DUSE_HTTP_PARSER=builtin \
    -DUSE_GSSAPI=OFF -DUSE_NTLMCLIENT=OFF -DUSE_ICONV=ON >/dev/null
  cmake --build "$b/libgit2" -j "$JOBS" --target install >/dev/null

  libtool -static -o "$prefix/libgit2-all.a" \
    "$prefix/lib/libgit2.a" "$prefix/lib/libssh2.a" \
    "$prefix/lib/libmbedtls.a" "$prefix/lib/libmbedx509.a" "$prefix/lib/libmbedcrypto.a" 2>/dev/null

  # Headers for Swift: libgit2's public headers plus a module map.
  rm -rf "$prefix/headers" && mkdir -p "$prefix/headers"
  cp -R "$prefix/include/git2.h" "$prefix/include/git2" "$prefix/headers/"
  cat > "$prefix/headers/module.modulemap" <<'EOF'
module Clibgit2 {
    header "git2.h"
    link "iconv"
    link framework "Security"
    link framework "CoreFoundation"
    export *
}
EOF
}

build iphoneos arm64
build iphonesimulator "arm64;x86_64"

rm -rf "$OUT" && mkdir -p "$(dirname "$OUT")"
xcodebuild -create-xcframework \
  -library "$WORK/install/iphoneos/libgit2-all.a" -headers "$WORK/install/iphoneos/headers" \
  -library "$WORK/install/iphonesimulator/libgit2-all.a" -headers "$WORK/install/iphonesimulator/headers" \
  -output "$OUT" >/dev/null
echo "✓ $OUT"
du -sh "$OUT"/*/libgit2-all.a
