#!/bin/sh
# Signs the simulator's Groove (a debug build from scripts/tv.sh sim) in to your server, for when
# the password is too long to type with the tvOS keyboard (it can't paste). Run it in your own
# Terminal: the password comes from a hidden prompt or your clipboard, goes to the app once as a
# launch variable, and is then kept in the simulator's Keychain. Nothing is written to a file.
set -eu
DEFAULT=${GROOVE_SERVER:-}
printf "Server%s: " "${DEFAULT:+ [$DEFAULT]}"; read -r ADDRESS
ADDRESS=${ADDRESS:-$DEFAULT}
[ -n "$ADDRESS" ] || { echo "No server address given." >&2; exit 1; }
printf "Username: "; read -r USER_NAME
printf "Password (leave empty to use the clipboard): "; stty -echo; read -r PASSWORD; stty echo; echo
[ -n "$PASSWORD" ] || PASSWORD=$(pbpaste)
[ -n "$PASSWORD" ] || { echo "No password given and the clipboard is empty." >&2; exit 1; }
xcrun simctl terminate booted com.bbergle.groove 2>/dev/null || true
SIMCTL_CHILD_GROOVE_SIGNIN_ADDRESS="$ADDRESS" \
SIMCTL_CHILD_GROOVE_SIGNIN_USER="$USER_NAME" \
SIMCTL_CHILD_GROOVE_SIGNIN_PASSWORD="$PASSWORD" \
  xcrun simctl launch booted com.bbergle.groove >/dev/null
echo "Groove relaunched; it signs in on start. Check the simulator."
