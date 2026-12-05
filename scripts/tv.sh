#!/bin/sh
# scripts/tv.sh gen            generate Groove.xcodeproj
# scripts/tv.sh sim            build, install and launch in the tvOS simulator
# scripts/tv.sh device <id>    build signed with the team in team.local, install and launch on an Apple TV
set -eu
cd "$(dirname "$0")/.."
xcodegen generate --quiet
APP_ID=com.bbergle.groove
DD=build/dd
case "${1:-gen}" in
  gen) ;;
  sim)
    SIM=$(xcrun simctl list devices available | grep -m1 "Apple TV" | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')
    [ -n "$SIM" ] || { echo "no Apple TV simulator installed" >&2; exit 1; }
    xcrun simctl boot "$SIM" 2>/dev/null || true
    xcodebuild -quiet -project Groove.xcodeproj -scheme Groove -destination "id=$SIM" -derivedDataPath "$DD" build
    xcrun simctl install "$SIM" "$DD/Build/Products/Debug-appletvsimulator/Groove.app"
    xcrun simctl launch "$SIM" "$APP_ID"
    ;;
  device)
    DEVICE=${2:?usage: tv.sh device <id> (xcrun devicectl list devices)}
    TEAM=$(tr -d ' \n' < team.local 2>/dev/null || true)
    [ -n "$TEAM" ] || { echo "Put your Apple team id in team.local" >&2; exit 1; }
    xcodebuild -quiet -project Groove.xcodeproj -scheme Groove -configuration Release -destination "id=$DEVICE" \
      -derivedDataPath "$DD" -allowProvisioningUpdates -allowProvisioningDeviceRegistration DEVELOPMENT_TEAM="$TEAM" build
    xcrun devicectl device install app --device "$DEVICE" "$DD/Build/Products/Release-appletvos/Groove.app"
    xcrun devicectl device process launch --device "$DEVICE" "$APP_ID"
    ;;
  *) echo "unknown command: $1" >&2; exit 1 ;;
esac
