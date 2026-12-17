#!/bin/bash
# Builds Zadur mobile for the App Store, signs it and uploads it to App Store Connect, where it
# appears under TestFlight once Apple has processed it (usually 10–30 minutes).
#   scripts/upload-testflight.sh                build, sign and upload
#   scripts/upload-testflight.sh --export-only  build and sign only: build/TestFlight/<build>/ZadurMobile.ipa
#
# Needs: the paid team in ZadurMobile/Signing.local.xcconfig (see ZadurMobile/Signing.xcconfig),
# Xcode signed in with an Apple account that may upload for that team (Account Holder, Admin or
# App Manager), and the app's record in App Store Connect (docs/testflight.md).
# Instead of Xcode's account, an App Store Connect API key works too:
#   ASC_KEY_PATH=~/keys/AuthKey_XXXX.p8 ASC_KEY_ID=XXXX ASC_ISSUER_ID=… scripts/upload-testflight.sh
#
# Each upload gets a new build number, the time in UTC (20261214.153200), so it always rises.
# The version (1.1.0) comes from project.yml. build/TestFlight/uploads.log notes which commit
# each build came from.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
DESTINATION=upload
case "${1:-}" in
  "") ;;
  --export-only) DESTINATION=export ;;
  *) echo "Usage: scripts/upload-testflight.sh [--export-only]" >&2; exit 2 ;;
esac

TEAM="$(sed -n 's/^ *DEVELOPMENT_TEAM *= *\([A-Z0-9]*\).*/\1/p' ZadurMobile/Signing.local.xcconfig 2>/dev/null | head -1)"
if [ -z "$TEAM" ]; then
  echo "✗ No team yet. Put  DEVELOPMENT_TEAM = <your team's ID>  into ZadurMobile/Signing.local.xcconfig" >&2
  exit 1
fi
if [ ! -d ZadurMobile/Vendor/libgit2.xcframework ]; then
  echo "✗ libgit2 is missing. Build it first (downloads its sources): scripts/build-libgit2-ios.sh" >&2
  exit 1
fi
AUTH=()
if [ -n "${ASC_KEY_PATH:-}" ]; then
  AUTH=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "${ASC_KEY_ID:?ASC_KEY_ID is missing}"
        -authenticationKeyIssuerID "${ASC_ISSUER_ID:?ASC_ISSUER_ID is missing}")
fi

BUILD="$(date -u +%Y%m%d.%H%M%S)"
COMMIT="$(git rev-parse --short HEAD)"
if [ -n "$(git status --porcelain --untracked-files=normal)" ]; then
  COMMIT="$COMMIT + uncommitted changes"
  echo "! There are uncommitted changes. They go into this build, but no commit holds them yet."
fi
VERSION="$(sed -n 's/^ *MARKETING_VERSION: *"\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' project.yml | head -1)"
OUT="build/TestFlight/$BUILD"
mkdir -p "$OUT"

echo "▸ Generating Xcode project"
xcodegen generate --quiet

echo "▸ Building $VERSION ($BUILD) for the App Store"
xcodebuild archive -project Zadur.xcodeproj -scheme ZadurMobile -configuration Release \
  -destination "generic/platform=iOS" -archivePath "$OUT/ZadurMobile.xcarchive" \
  -allowProvisioningUpdates ${AUTH[@]+"${AUTH[@]}"} CURRENT_PROJECT_VERSION="$BUILD" -quiet

cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>$DESTINATION</string>
  <key>teamID</key><string>$TEAM</string>
  <key>signingStyle</key><string>automatic</string>
  <key>uploadSymbols</key><true/>
  <key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST

if [ "$DESTINATION" = upload ]; then echo "▸ Signing and uploading"; else echo "▸ Signing"; fi
# Xcode packs the app with macOS's /usr/bin/rsync, which starts a second "rsync" found in PATH.
# A Homebrew rsync there doesn't know Apple's options ("Copy failed"), so macOS's own comes first.
PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH" xcodebuild -exportArchive -archivePath "$OUT/ZadurMobile.xcarchive" -exportPath "$OUT" \
  -exportOptionsPlist "$OUT/ExportOptions.plist" -allowProvisioningUpdates ${AUTH[@]+"${AUTH[@]}"} -quiet

if [ "$DESTINATION" = upload ]; then
  echo "$(date '+%Y-%m-%d %H:%M')  $VERSION ($BUILD)  from $COMMIT" >> build/TestFlight/uploads.log
  echo "✓ Uploaded $VERSION ($BUILD). It shows in App Store Connect › TestFlight once Apple has processed it."
else
  echo "✓ Signed, not uploaded: $OUT/ZadurMobile.ipa"
fi
