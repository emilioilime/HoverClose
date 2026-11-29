#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/module-cache
stage=$(mktemp -d /private/tmp/HoverClose-build.XXXXXX)
app="$stage/HoverClose.app"
mkdir -p "$app/Contents/MacOS"
xcrun swiftc -swift-version 5 -O -module-cache-path "$PWD/build/module-cache" \
  Sources/Policy.swift Sources/Applications.swift Sources/Accessibility.swift Sources/Engine.swift Sources/main.swift -o "$app/Contents/MacOS/HoverClose" \
  -framework AppKit -framework ApplicationServices -framework Carbon
cp Info.plist "$app/Contents/Info.plist"
xattr -cr "$app"
python3 scripts/sign.py "$app"
codesign --verify --deep --strict --verbose=2 "$app"
ditto -c -k --norsrc --keepParent "$app" "$PWD/build/HoverClose.zip"
printf '%s\n' "$app" > build/latest-app-path.txt
echo "Verified app: $app"
echo "Archive: $PWD/build/HoverClose.zip"
