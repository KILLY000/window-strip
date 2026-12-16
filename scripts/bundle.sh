#!/bin/zsh
# Builds build/Window Strip.app as a universal (arm64 + x86_64) app.
#   scripts/bundle.sh <signing identity> [version]
# The identity is a certificate name or hash, or "-" for an ad-hoc signature.
set -euo pipefail
cd "${0:A:h}/.."
identity="$1"
version="${2:-0.1}"

app="build/Window Strip.app"
rm -rf "$app" build/arch
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" build/arch
cp Resources/AppIcon.icns "$app/Contents/Resources/"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "${arch}-apple-macos14.0" -o "build/arch/${arch}" Sources/main.swift
done
lipo -create -output "$app/Contents/MacOS/WindowStrip" build/arch/arm64 build/arch/x86_64
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>WindowStrip</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleIdentifier</key><string>io.github.killy000.window-strip</string>
  <key>CFBundleName</key><string>Window Strip</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${version}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign "$identity" "$app"
echo "built: $app"
