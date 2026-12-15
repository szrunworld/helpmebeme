#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="dist/HelpMeBeMe.app"
mkdir -p "$app/Contents/MacOS"
swiftc -target "$(uname -m)-apple-macosx14.0" -swift-version 5 -parse-as-library Sources/*.swift -o "$app/Contents/MacOS/HelpMeBeMe"
cp Info.plist "$app/Contents/"
codesign --force --sign - --entitlements macOS.entitlements "$app"
codesign --verify --strict "$app"
echo "$PWD/$app"
