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
codesign --force --sign "${SIGN_IDENTITY:--}" "$APP"
echo "built $APP"
