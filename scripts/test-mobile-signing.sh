#!/bin/bash
# Signatures and timestamps between the Mac and Zadur mobile: the Mac's code signs and stamps a
# book, the app checks it in the simulator and goes on writing, signing and stamping
# (ZadurMobile/Tests/ProofTests.swift), and git, openssl and ssh-keygen check the result here.
# Throwaway keys and a local timestamp authority; nothing leaves this Mac.
#
#   scripts/test-mobile-signing.sh <simulator UDID>
set -euo pipefail
cd "$(dirname "$0")/.."
DEVICE=${1:?"Which simulator? (xcrun simctl list devices)"}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/home" "$WORK/book"
printf '[gc]\n\tauto = 0\n[maintenance]\n\tauto = false\n' > "$WORK/home/.gitconfig"

swift build --quiet --package-path ZadurMobile/TestServer/BookMaker
maker() {
  HOME="$WORK/home" GIT_CONFIG_GLOBAL="$WORK/home/.gitconfig" GIT_CONFIG_NOSYSTEM=1 \
    ZadurMobile/TestServer/BookMaker/.build/debug/BookMaker "$@"
}
maker signed "$WORK/book"

xcodegen generate --quiet
TEST_RUNNER_ZADUR_SIGNED_BOOK="$WORK/book" xcodebuild test -quiet -project Zadur.xcodeproj -scheme ZadurMobile \
  -only-testing:ZadurMobileTests/ProofTests -destination "id=$DEVICE" -derivedDataPath build/MobileTest ARCHS=arm64

maker check-signed "$WORK/book"
