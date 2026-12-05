#!/bin/sh
# Drives Groove in the Apple TV simulator with remote presses and saves screenshots.
#   scripts/drive.sh SHOTS_DIR "down*2 right select shot:album" [GROOVE_TEST_X=value ...]
# See Tests/GrooveUITests/Drive.swift for the steps.
set -eu
cd "$(dirname "$0")/.."
SHOTS=$1; STEPS=$2; shift 2
mkdir -p "$SHOTS"
for pair in "$@"; do export "TEST_RUNNER_$pair"; done
SIM=$(xcrun simctl list devices available | grep -m1 "Apple TV" | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
TEST_RUNNER_GROOVE_DRIVE="$STEPS" TEST_RUNNER_GROOVE_SHOTS="$SHOTS" \
  xcodebuild -quiet -project Groove.xcodeproj -scheme Groove -destination "id=$SIM" -derivedDataPath build/dd \
  test -only-testing:GrooveUITests/Drive/testDrive 2>&1 | grep -E "error|failed" || true
ls "$SHOTS"
