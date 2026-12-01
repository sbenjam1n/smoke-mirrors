#!/bin/bash
# Builds build/SmokeMirrors.app with the Command Line Tools (no Xcode needed).
set -euo pipefail
cd "$(dirname "$0")"
APP=build/SmokeMirrors.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14.0" \
  -o "$APP/Contents/MacOS/SmokeMirrors" Sources/*.swift
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Sources/Shaders.metal "$APP/Contents/Resources/Shaders.metal"
# Sign with the local identity if present (stable across rebuilds, so permissions stick), else ad-hoc.
KC="$HOME/Library/Application Support/SmokeMirrors/signing/smokemirrors.keychain-db"
if [ -z "${SIGN_IDENTITY:-}" ] && [ -f "$KC" ]; then
  security unlock-keychain -p "$(cat "$(dirname "$KC")/password")" "$KC"
  # codesign only finds identities in keychains on the search list: add ours just for this call
  ORIG=()
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"; line="${line%\"}"; line="${line#\"}"
    [ -n "$line" ] && ORIG+=("$line")
  done < <(security list-keychains -d user)
  trap 'security list-keychains -d user -s "${ORIG[@]}"' EXIT
  security list-keychains -d user -s "${ORIG[@]}" "$KC"
  codesign --force --keychain "$KC" --sign "Smoke Mirrors Local Signing" "$APP"
  security list-keychains -d user -s "${ORIG[@]}"
  trap - EXIT
else
  codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
fi
echo "built $APP"
