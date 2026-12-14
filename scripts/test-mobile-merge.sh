#!/bin/bash
# Compares Zadur mobile's merging with the Mac's: the Mac's code makes books that two sides went
# on writing and merges them, then the app does the same in the simulator (ZadurMobile/Tests).
#
#   scripts/test-mobile-merge.sh <simulator UDID> [number of random cases]
set -euo pipefail
cd "$(dirname "$0")/.."
DEVICE=${1:?"Which simulator? (xcrun simctl list devices)"}
RANDOM_CASES=${2:-100}
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir "$WORK/home"

swift build --quiet --package-path ZadurMobile/TestServer/BookMaker
# Away from the user's own git settings; and git mustn't tidy up in the background while books
# are being copied.
printf '[gc]\n\tauto = 0\n[maintenance]\n\tauto = false\n' > "$WORK/home/.gitconfig"
HOME="$WORK/home" GIT_CONFIG_GLOBAL="$WORK/home/.gitconfig" GIT_CONFIG_NOSYSTEM=1 \
  ZadurMobile/TestServer/BookMaker/.build/debug/BookMaker merges "$WORK/cases" "$RANDOM_CASES" > "$WORK/cases.log"
echo "$(wc -l < "$WORK/cases.log" | tr -d ' ') cases, $(grep -vc "ohne Nachfrage" "$WORK/cases.log") with something to decide"

xcodegen generate --quiet
TEST_RUNNER_ZADUR_MERGE_CASES="$WORK/cases" xcodebuild test -quiet -project Zadur.xcodeproj -scheme ZadurMobile \
  -destination "id=$DEVICE" -derivedDataPath build/MobileTest ARCHS=arm64
