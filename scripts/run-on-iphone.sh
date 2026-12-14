#!/bin/bash
# Builds Zadur mobile, installs it on your iPhone or iPad and starts it.
#   scripts/run-on-iphone.sh             the one iPhone paired with this Mac
#   scripts/run-on-iphone.sh "iPad Air"  a device by (part of) its name or model
#
# Needs: Xcode signed in with your Apple account, your team in
# ZadurMobile/Signing.local.xcconfig (see ZadurMobile/Signing.xcconfig), and on the device
# Developer Mode (Settings › Privacy & Security). Signing registers the device and the app's
# identifier in your developer account the first time.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
WANTED="${1:-}"
BUNDLE_ID=io.github.booneynoobington.zadur.mobile

if ! grep -qs '^ *DEVELOPMENT_TEAM *= *[A-Z0-9]' ZadurMobile/Signing.local.xcconfig; then
  echo "✗ No team yet. Put  DEVELOPMENT_TEAM = <your team's ID>  into ZadurMobile/Signing.local.xcconfig" >&2
  exit 1
fi
if [ ! -d ZadurMobile/Vendor/libgit2.xcframework ]; then
  echo "✗ libgit2 is missing. Build it first (downloads its sources): scripts/build-libgit2-ios.sh" >&2
  exit 1
fi

LIST="$(mktemp)"
trap 'rm -f "$LIST"' EXIT
xcrun devicectl list devices --json-output "$LIST" >/dev/null
# One line: the device's UDID, a tab, its name.
DEVICE="$(python3 -I - "$LIST" "$WANTED" <<'PY'
import json, sys
wanted = sys.argv[2].lower()
found, away, off = [], [], []
for device in json.load(open(sys.argv[1]))["result"]["devices"]:
    hardware, properties = device.get("hardwareProperties", {}), device.get("deviceProperties", {})
    if hardware.get("reality") != "physical" or not hardware.get("udid"):
        continue
    name, model, kind = properties.get("name", "?"), hardware.get("marketingName", "?"), hardware.get("deviceType")
    if wanted:
        if wanted not in f"{name} {model}".lower() or kind not in ("iPhone", "iPad"):
            continue
    elif kind != "iPhone":
        continue
    entry = (hardware["udid"], f"{name} ({model})")
    if properties.get("developerModeStatus") != "enabled":
        off.append(entry)
    # A paired device the Mac can't see right now (no cable, not on this network) has no
    # transport; Xcode then doesn't offer it as a destination at all.
    elif not device.get("connectionProperties", {}).get("transportType"):
        away.append(entry)
    else:
        found.append(entry)
if len(found) == 1:
    print("\t".join(found[0]))
    sys.exit()
if found:
    sys.exit("✗ Several devices, name one of them:\n" + "\n".join("    " + label for _, label in found))
if away:
    sys.exit("✗ This Mac can't reach " + " or ".join(label for _, label in away) + " right now.\n"
             "  Connect it by cable, or unlock it on the same Wi-Fi as this Mac, then run this again.\n"
             "  Over Wi-Fi only if Xcode › Window › Devices and Simulators has \"Connect via network\" ticked for it.")
if off:
    sys.exit("✗ Developer Mode is off on:\n" + "\n".join("    " + label for _, label in off)
             + "\n  Turn it on there: Settings › Privacy & Security › Developer Mode")
sys.exit("✗ No such device. Connect it to this Mac by cable and tap Trust on it.")
PY
)"
UDID="${DEVICE%%$'\t'*}"
NAME="${DEVICE#*$'\t'}"

echo "▸ Generating Xcode project"
xcodegen generate --quiet

echo "▸ Building for $NAME"
xcodebuild -project Zadur.xcodeproj -scheme ZadurMobile -configuration Release \
  -destination "id=$UDID" -derivedDataPath build/MobileDevice \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration -quiet build

echo "▸ Installing"
xcrun devicectl device install app --device "$UDID" \
  build/MobileDevice/Build/Products/Release-iphoneos/ZadurMobile.app >/dev/null

echo "▸ Starting"
if ! launch_output="$(xcrun devicectl device process launch --device "$UDID" "$BUNDLE_ID" 2>&1)"; then
  # The app is installed either way; a locked device only refuses to start it.
  if grep -q "Locked" <<<"$launch_output"; then
    echo "✓ Zadur is installed on $NAME. It was locked, so unlock it and open Zadur there."
    exit 0
  fi
  echo "$launch_output" >&2
  echo "✗ Zadur is installed on $NAME but didn't start. Open it there by hand." >&2
  exit 1
fi
echo "✓ Zadur is running on $NAME"
