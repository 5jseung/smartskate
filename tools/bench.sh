#!/bin/sh
# Runs the app's real tracker against this Mac's camera, to try the whole chain at a desk.
# Needs camera access for whatever terminal you run it from.
#
#   ./tools/bench.sh                      25 seconds, back-camera orientation
#   ./tools/bench.sh --seconds 40 --voice  longer, and it talks
#   ./tools/bench.sh --front               selfie orientation (mirrored)
#   ./tools/bench.sh --save /tmp/track.json   keep the track for tools/tune.sh
set -e
here=$(cd "$(dirname "$0")" && pwd)
app="$here/../ios-app/SmartSkate"
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
swiftc -O -o "$build/bench" \
  "$app/TrackSample.swift" "$app/Appearance.swift" "$app/FramePrep.swift" \
  "$app/TrackerVoice.swift" "$app/PersonTracker.swift" "$app/AutoMarker.swift" \
  "$here/tracker-bench/main.swift"
"$build/bench" "$@"
