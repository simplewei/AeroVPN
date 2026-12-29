#!/bin/bash
set -eu
cd "$(dirname "$0")"
app=build/AeroVPN.app/Contents
mkdir -p "$app/MacOS" "$app/Resources"
{
  echo 'let tunDriver = #"""'
  /bin/bash TUN.command --source
  echo '"""#'
} > build/TUNDriver.swift
swiftc -target "$(uname -m)-apple-macosx13.0" -parse-as-library -swift-version 5 -O AeroVPN.swift build/TUNDriver.swift Drive.swift Sync.swift -o "$app/MacOS/AeroVPN"
cp engine.pl GoogleSecret.pm Routes.pm "$app/Resources/"
if [ -f "$app/Resources/TUN.command" ]; then unlink "$app/Resources/TUN.command"; fi
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>AeroVPN</string>
<key>CFBundleIdentifier</key><string>dev.simplewei.AeroVPN</string>
<key>CFBundleName</key><string>AeroVPN</string>
<key>CFBundleVersion</key><string>1</string>
<key>CFBundleShortVersionString</key><string>0.6.1</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
PLIST
codesign --force --sign - build/AeroVPN.app
codesign --verify build/AeroVPN.app
