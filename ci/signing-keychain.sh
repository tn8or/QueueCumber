#!/bin/bash
# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.
#
# A keychain of the TestFlight workflow's own on the self-hosted Mac. The
# runner is a background service: it can't unlock the login keychain or
# answer its prompts, so Xcode keeps the development certificate it creates
# here instead.
#
#   signing-keychain.sh use      unlock it and make it the user's default
#                                (Xcode stores new certificates in the default)
#   signing-keychain.sh restore  put the user's own default and search list back
#
# The user's setup is saved to a file before it is changed, and `use` first
# restores any setup a crashed run left behind, so it is never lost.

set -euo pipefail

DIR="$HOME/.queuecumber-ci"
KC="$HOME/Library/Keychains/queuecumber-ci.keychain-db"
SAVED="$DIR/original-keychains"   # line 1: default, then the search list

restore() {
  [ -f "$SAVED" ] || return 0
  local default
  default=$(head -n 1 "$SAVED")
  local list=()
  while IFS= read -r line; do
    [ -n "$line" ] && list+=("$line")
  done < <(tail -n +2 "$SAVED")
  security default-keychain -d user -s "$default"
  if [ ${#list[@]} -gt 0 ]; then
    security list-keychains -d user -s "${list[@]}"
  fi
  rm -f "$SAVED"
  security lock-keychain "$KC" 2>/dev/null || true
}

use() {
  mkdir -p "$DIR"
  chmod 700 "$DIR"
  # A run that crashed before restoring: put the user's setup back first.
  restore

  if [ ! -f "$DIR/keychain-password" ]; then
    ( umask 077; openssl rand -hex 32 > "$DIR/keychain-password" )
  fi
  local pass
  pass=$(cat "$DIR/keychain-password")
  [ -f "$KC" ] || security create-keychain -p "$pass" "$KC"
  security unlock-keychain -p "$pass" "$KC"
  security set-keychain-settings -lut 3600 "$KC"   # locks after an hour unused

  # Save the user's setup, one path per line (paths may contain spaces).
  local list=()
  while IFS= read -r line; do
    line=$(echo "$line" | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//')
    [ -n "$line" ] && [ "$line" != "$KC" ] && list+=("$line")
  done < <(security list-keychains -d user)
  {
    security default-keychain -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//'
    printf '%s\n' ${list[@]+"${list[@]}"}
  } > "$SAVED"
  chmod 600 "$SAVED"

  security list-keychains -d user -s "$KC" ${list[@]+"${list[@]}"}
  security default-keychain -d user -s "$KC"
  # Let codesign use the keys in it without asking.
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" "$KC" >/dev/null 2>&1 || true
}

allow_codesign() {
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
    -k "$(cat "$DIR/keychain-password")" "$KC" > /dev/null   # stdout lists every key; errors still show
}

case "${1:-}" in
  use) use ;;
  restore) restore ;;
  allow-codesign) allow_codesign ;;
  *) echo "usage: $0 use|restore|allow-codesign" >&2; exit 2 ;;
esac
