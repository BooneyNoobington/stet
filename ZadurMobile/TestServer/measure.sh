#!/bin/bash
# Timed runs of Zadur mobile in the simulator: for each address, a fresh clone, opening (table
# of contents with every scene's words), an edit, a version (commit) and sending it (push).
# Results: the app's Documents/spike-results.json (one entry per run).
#
#   measure.sh <device UDID> <runs> <address> [address …]
set -euo pipefail
DEVICE=$1 RUNS=$2; shift 2
APP=io.github.booneynoobington.zadur.mobile
for address in "$@"; do
  for run in $(seq 1 "$RUNS"); do
    echo "▸ $address (run $run)"
    xcrun simctl launch --console-pty --terminate-running-process "$DEVICE" "$APP" \
      -spikeSteps clone,open,edit,commit,push -spikeAddress "$address" -spikeExit YES 2>&1 \
      | grep --line-buffered "ZADUR-SPIKE spike" | sed 's/.*ZADUR-SPIKE spike /  /' || true
  done
done
