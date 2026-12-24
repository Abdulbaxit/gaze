#!/usr/bin/env bash
# Builds the download for GitHub Releases: a universal Gaze.app (Apple silicon and Intel) in
# dist/Gaze-<version>.zip, and prints its SHA-256.
# Usage: scripts/release.sh
set -euo pipefail
cd "$(dirname "$0")/.."

version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
for arch in arm64 x86_64; do
  swift build -c release --triple "$arch-apple-macosx14.0"
done

app="dist/Gaze.app"
rm -rf dist
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create -output "$app/Contents/MacOS/Gaze" \
  .build/arm64-apple-macosx/release/Gaze .build/x86_64-apple-macosx/release/Gaze
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp -R Resources/Models "$app/Contents/Resources/Models"
# Ad hoc, never your own certificate: its name (often your email) would ship inside the download.
# Gaze isn't notarized (that needs a paid Apple developer account), so the first launch needs
# System Settings → Privacy & Security → Open Anyway.
codesign --force --sign - "$app"

zip="dist/Gaze-$version.zip"
ditto -c -k --keepParent "$app" "$zip"
lipo -archs "$app/Contents/MacOS/Gaze"
echo "Built $zip"
shasum -a 256 "$zip"
