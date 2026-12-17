#!/bin/zsh
# Builds build/FluidRef.app (ad-hoc signed). Run: open -n build/FluidRef.app --args <mode> [--duration s] [--curve c]
set -euo pipefail
cd "${0:A:h}/.."
APP=build/FluidRef.app
mkdir -p $APP/Contents/MacOS
swiftc -O refapp/main.swift -o $APP/Contents/MacOS/FluidRef
cat > $APP/Contents/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>dev.fluidfullscreen.refapp</string>
<key>CFBundleName</key><string>FluidRef</string>
<key>CFBundleExecutable</key><string>FluidRef</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>0.1</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PL
codesign -s - -f $APP >/dev/null 2>&1
echo $APP
