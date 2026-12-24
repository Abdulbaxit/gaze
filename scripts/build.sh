#!/usr/bin/env bash
# Builds build/Gaze.app with the Command Line Tools alone; Xcode isn't needed.
# Usage: scripts/build.sh [release|debug]
set -euo pipefail
cd "$(dirname "$0")/.."

config="${1:-release}"
swift build -c "$config"

app="build/Gaze.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp ".build/$config/Gaze" "$app/Contents/MacOS/Gaze"
cp Resources/Info.plist "$app/Contents/Info.plist"
if [ -d Resources/Models ]; then
  cp -R Resources/Models "$app/Contents/Resources/Models"
fi
if [ -f Resources/AppIcon.icns ]; then
  cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
fi

# Sign with an Apple Development certificate when there is one. Its team ID gives Gaze a stable
# identity, so macOS keeps Gaze's Camera and Accessibility permissions and lets every rebuild read
# the keychain items an earlier build saved. A self-signed certificate has no team ID, so the
# keychain ties each item to the exact build that saved it.
# Override with GAZE_SIGN_IDENTITY (a certificate name or SHA-1). Falls back to the self-signed
# certificate Barkley uses, then to ad hoc signing.
identity="${GAZE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning |
  awk '/"Apple Development:/ { print $2; exit }')}"
if [ -n "$identity" ] && codesign --force --sign "$identity" "$app" 2>/dev/null; then
  echo "Signed with $(codesign -dvv "$app" 2>&1 | sed -n 's/^Authority=//p' | head -1)"
elif security find-certificate -c "Barkley Development" >/dev/null 2>&1 &&
   codesign --force --sign "Barkley Development" "$app" 2>/dev/null; then
  echo "Signed with Barkley Development (keychain items break on every rebuild)"
else
  codesign --force --sign - "$app" >/dev/null
  echo "Signed ad hoc (permissions reset on every rebuild)"
fi

echo "Built $app"
