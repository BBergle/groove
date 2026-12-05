#!/bin/sh
# Builds Groove and runs its unit tests in the Apple TV simulator.
set -eu
cd "$(dirname "$0")/.."
xcodegen generate --quiet
SIM=$(xcrun simctl list devices available | grep -m1 "Apple TV" | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
xcodebuild -quiet -project Groove.xcodeproj -scheme Groove -destination "id=$SIM" -derivedDataPath build/dd test -skip-testing:GrooveUITests
echo "Groove builds and its tests pass."
