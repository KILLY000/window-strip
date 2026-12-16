#!/bin/zsh
# Builds Window Strip.app, installs it to ~/Applications and restarts it.
# Signed with the Apple Development certificate so the Accessibility and
# Screen Recording grants survive rebuilds.
set -euo pipefail
cd "${0:A:h}"
# Signing identity: WINDOW_STRIP_IDENTITY, else the certificate the installed copy was signed
# with (so the privacy grants carry over), else the first Apple Development certificate.
installed=~/Applications/"Window Strip.app"
identity="${WINDOW_STRIP_IDENTITY:-}"
[[ -z "$identity" && -d "$installed" ]] &&
  identity="$(codesign -dvv "$installed" 2>&1 | sed -n 's/^Authority=\(Apple Development: .*\)$/\1/p' | head -1)"
[[ -z "$identity" ]] &&
  identity="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')"
[[ -n "$identity" ]] || { echo "no Apple Development certificate; set WINDOW_STRIP_IDENTITY" >&2; exit 1; }

app="build/Window Strip.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
swiftc -O -swift-version 5 -o "$app/Contents/MacOS/WindowStrip" Sources/main.swift
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>WindowStrip</string>
  <key>CFBundleIdentifier</key><string>io.github.killy000.window-strip</string>
  <key>CFBundleName</key><string>Window Strip</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
codesign --force --sign "$identity" "$app"

pkill -x WindowStrip || true
mkdir -p ~/Applications
rm -rf ~/Applications/"Window Strip.app"
cp -R "$app" ~/Applications/
open ~/Applications/"Window Strip.app"
echo "installed and started: ~/Applications/Window Strip.app"
