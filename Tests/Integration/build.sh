#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
stage=$(mktemp -d /private/tmp/HoverClose-fixture.XXXXXX)
app="$stage/HoverClose Test Fixture.app"
mkdir -p "$app/Contents/MacOS" build/module-cache
xcrun swiftc -swift-version 5 -module-cache-path "$PWD/build/module-cache" Tests/Integration/Fixture.swift -o "$app/Contents/MacOS/Fixture" -framework AppKit
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.emilio.HoverCloseTestFixture</string>
<key>CFBundleExecutable</key><string>Fixture</string>
<key>CFBundleName</key><string>HoverClose Test Fixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
codesign --force --sign - "$app"
xcrun swiftc -swift-version 5 -module-cache-path "$PWD/build/module-cache" Tests/Integration/Driver.swift -o "$stage/driver" -framework AppKit -framework ApplicationServices
printf '%s\n' "$stage" > build/fixture-path.txt
printf 'FIXTURE_STAGE=%s\n' "$stage"
