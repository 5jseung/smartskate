#!/bin/sh
# Scores auto-marking against the moments I marked by hand, on the Mac, from logs copied off
# the phone. No Xcode, no simulator, no rink.
#
#   1. On the iPhone: Files > On My iPhone > SmartSkate. Copy that folder to the Mac
#      (AirDrop it, or drag it out in Finder).
#   2. ./tools/tune.sh ~/Downloads/SmartSkate
#
#   --list   show which of my marks it missed and which moments it invented
#   --sweep  try each threshold at a range of values and show what it does to the score
set -e
here=$(cd "$(dirname "$0")" && pwd)
app="$here/../ios-app/SmartSkate"
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
swiftc -O -o "$build/tune" \
  "$app/Models.swift" "$app/TrackSample.swift" "$app/AutoMarker.swift" \
  "$here/automarker-tuner/main.swift"
"$build/tune" "$@"
