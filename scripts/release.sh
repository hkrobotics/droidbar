#!/bin/bash
# Builds a universal Release app, signs it with a Developer ID, has Apple notarize it,
# and zips it for a GitHub release. Uses the Apple account signed in to Xcode.
# Usage: scripts/release.sh   -> dist/Droidbar-<version>.zip and its sha256
set -euo pipefail
cd "$(dirname "$0")/.."

team="${DROIDBAR_TEAM_ID:-9VP2T98HX9}"
version=$(awk -F'"' '/CFBundleShortVersionString/ {print $2}' project.yml)
# .noindex keeps Spotlight and Launchpad from listing the intermediate app copies.
work="${TMPDIR:-/tmp}/droidbar-release.noindex"
rm -rf "$work"; mkdir -p "$work"

options() { # $1 = file, $2 = extra plist keys
  cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>developer-id</string>
<key>teamID</key><string>$team</string>
<key>signingStyle</key><string>automatic</string>
$2
</dict></plist>
PLIST
}

xcodegen generate >/dev/null
echo "Archiving ${version}"
xcodebuild -project Droidbar.xcodeproj -scheme Droidbar -configuration Release \
  -derivedDataPath "$work/dd" -archivePath "$work/Droidbar.xcarchive" \
  ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
  CODE_SIGN_STYLE=Automatic DEVELOPMENT_TEAM="$team" CODE_SIGN_IDENTITY="Apple Development" \
  ENABLE_HARDENED_RUNTIME=YES -allowProvisioningUpdates archive 2>&1 | grep -E " error:|ARCHIVE" || true
[ -d "$work/Droidbar.xcarchive" ] || { echo "archive failed" >&2; exit 1; }

# The binary must not carry this machine's paths.
if strings -a "$work/Droidbar.xcarchive/Products/Applications/Droidbar.app/Contents/MacOS/Droidbar" | grep -q "/Users/"; then
  echo "refusing to package: the binary contains a /Users/ path" >&2
  exit 1
fi

echo "Uploading to Apple's notary service…"
options "$work/upload.plist" "<key>destination</key><string>upload</string>"
upload_log=$(xcodebuild -exportArchive -archivePath "$work/Droidbar.xcarchive" -exportPath "$work/upload" \
  -exportOptionsPlist "$work/upload.plist" -allowProvisioningUpdates 2>&1 || true)
if ! grep -q "EXPORT SUCCEEDED" <<<"$upload_log"; then
  grep -E "error|Accounts" <<<"$upload_log" >&2 || true
  echo "upload failed. If it says No Accounts, sign in again in Xcode > Settings > Accounts" >&2
  exit 1
fi

echo "Waiting for notarization…"
for _ in $(seq 1 45); do
  if xcodebuild -exportNotarizedApp -archivePath "$work/Droidbar.xcarchive" \
       -exportPath "$work/notarized" 2>&1 | grep -q "EXPORT SUCCEEDED"; then break; fi
  sleep 20
done
app="$work/notarized/Droidbar.app"
[ -d "$app" ] || { echo "notarization did not finish; see Xcode's Organizer" >&2; exit 1; }
xcrun stapler validate "$app" >/dev/null
spctl -a -vv "$app" 2>&1 | grep -q "Notarized Developer ID" || { echo "Gatekeeper does not accept the app" >&2; exit 1; }

mkdir -p dist
zip="dist/Droidbar-$version.zip"
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
rm -rf "$work"
echo "$zip"
shasum -a 256 "$zip" | awk '{print $1}'
