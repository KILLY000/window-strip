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

scripts/bundle.sh "$identity"
app="build/Window Strip.app"

pkill -x WindowStrip || true
mkdir -p ~/Applications
rm -rf ~/Applications/"Window Strip.app"
cp -R "$app" ~/Applications/
open ~/Applications/"Window Strip.app"
echo "installed and started: ~/Applications/Window Strip.app"
