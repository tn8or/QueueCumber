#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# Fails unless the signed app in an .ipa carries every entitlement in the
# project's entitlements file, and its provisioning profile allows each one.
# Catches a profile made without a capability (say CarPlay audio not yet
# enabled on the App ID) before the build reaches TestFlight.
#
#   check-entitlements.sh Queuecumber.ipa Queuecumber/Queuecumber.entitlements

set -euo pipefail
IPA="$1"
WANTED="$2"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

unzip -q "$IPA" -d "$WORK"
APP=$(find "$WORK/Payload" -maxdepth 1 -name '*.app' | head -n 1)
codesign -d --entitlements - --xml "$APP" > "$WORK/signed.plist" 2>/dev/null
security cms -D -i "$APP/embedded.mobileprovision" > "$WORK/profile.plist"
/usr/libexec/PlistBuddy -x -c 'Print :Entitlements' "$WORK/profile.plist" > "$WORK/allowed.plist"

missing=0
for key in $(/usr/libexec/PlistBuddy -c 'Print' "$WANTED" | sed -n 's/^    \([^ ]*\) = .*/\1/p'); do
  if ! /usr/libexec/PlistBuddy -c "Print :$key" "$WORK/signed.plist" >/dev/null 2>&1; then
    echo "::error::The signed app is missing the entitlement $key."
    missing=1
  fi
  if ! /usr/libexec/PlistBuddy -c "Print :$key" "$WORK/allowed.plist" >/dev/null 2>&1; then
    echo "::error::The provisioning profile doesn't allow $key. Is the capability enabled on the App ID?"
    missing=1
  fi
done
if [ "$missing" -ne 0 ]; then exit 1; fi
echo "Entitlements present and allowed:"
/usr/libexec/PlistBuddy -c 'Print' "$WORK/signed.plist"
