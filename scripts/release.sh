#!/bin/bash
# Builds a universal Release app and zips it for a GitHub release.
# Usage: scripts/release.sh   -> dist/Droidbar-<version>.zip and its sha256
set -euo pipefail
cd "$(dirname "$0")/.."

version=$(awk -F'"' '/CFBundleShortVersionString/ {print $2}' project.yml)
xcodegen generate >/dev/null
xcodebuild -project Droidbar.xcodeproj -scheme Droidbar -configuration Release \
  -derivedDataPath build/release ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  clean build | grep -E " error:|BUILD" || true

app=build/release/Build/Products/Release/Droidbar.app
[ -d "$app" ] || { echo "build failed" >&2; exit 1; }

# The binary must not carry this machine's paths.
if strings -a "$app/Contents/MacOS/Droidbar" | grep -q "/Users/"; then
  echo "refusing to package: the binary contains a /Users/ path" >&2
  exit 1
fi

mkdir -p dist
zip="dist/Droidbar-$version.zip"
rm -f "$zip"
ditto -c -k --keepParent --norsrc --noextattr "$app" "$zip"
echo "$zip"
shasum -a 256 "$zip" | awk '{print $1}'
