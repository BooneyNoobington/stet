#!/bin/bash
# Builds libgit2 for Zadur mobile: iOS devices (arm64) and the simulator (arm64, x86_64), with
# HTTPS through Apple's SecureTransport and no SSH. The app's only encryption is then Apple's own,
# which App Store distribution (France included) needs no export documents for; libssh2 would
# bring Mbed TLS's (docs/testflight.md, Encryption).
# Result: ZadurMobile/Vendor/libgit2.xcframework, a static library plus libgit2's headers and a
# module map (`import Clibgit2`). Not checked in; rerun this.
#
#   scripts/build-libgit2-ios.sh
#
# Needs cmake (brew install cmake). Sources come from the projects' GitHub releases, pinned by
# SHA-256, and are cached in build/libgit2-ios/downloads.
#
# Licence: libgit2 GPL-2.0 with the linking exception, which allows linking it into a GPL-3.0 app
# in the App Store.
set -euo pipefail

LIBGIT2_VERSION=1.9.7
LIBGIT2_SHA256=1a4fbe7589e814777ae76b64734ad80f4ecad22cd33a22682a2aaea4ae5375e7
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

rm -rf "$WORK/src" && mkdir -p "$WORK/src"
tar -xf "$WORK/downloads/libgit2-$LIBGIT2_VERSION.tar.gz" -C "$WORK/src"

# build <sdk> <archs>: one install prefix per SDK.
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

  echo "▸ libgit2 $LIBGIT2_VERSION ($sdk)"
  cmake -S "$WORK/src/libgit2-$LIBGIT2_VERSION" -B "$b/libgit2" "${common[@]}" \
    -DBUILD_TESTS=OFF -DBUILD_CLI=OFF -DBUILD_EXAMPLES=OFF -DBUILD_FUZZERS=OFF \
    -DUSE_SSH=OFF \
    -DUSE_HTTPS=SecureTransport -DUSE_SHA1=CollisionDetection -DUSE_SHA256=Builtin \
    -DUSE_BUNDLED_ZLIB=ON -DREGEX_BACKEND=builtin -DUSE_HTTP_PARSER=builtin \
    -DUSE_GSSAPI=OFF -DUSE_NTLMCLIENT=OFF -DUSE_ICONV=ON >/dev/null
  cmake --build "$b/libgit2" -j "$JOBS" --target install >/dev/null

  cp "$prefix/lib/libgit2.a" "$prefix/libgit2-all.a"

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
