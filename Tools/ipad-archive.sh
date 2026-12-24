#!/bin/bash
# Build for a generic iPad device, not a simulator or a connected iPad.
# No user account, signing certificate, provisioning or upload is used.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || "${1:-}" == -* ]]; then
  echo "Usage: ./Tools/ipad-archive.sh [NEW_PATH.xcarchive]" >&2; exit 2
fi
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
build=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' Info.plist)
mkdir -p build
out="${1:-$PWD/build/TankPrint-iPad-$version-$build-$(date -u +%Y%m%dT%H%M%SZ).xcarchive}"
[[ "$out" == /* ]] || out="$PWD/$out"
if [[ "$out" != *.xcarchive || -e "$out" || -L "$out" ]]; then
  echo 'Choose a new .xcarchive path (an existing archive is never overwritten).' >&2; exit 2
fi
mkdir -p "$(dirname "$out")"
xcodebuild -quiet -project TankPrintiPad.xcodeproj -scheme TankPrintiPad \
  -configuration Release -destination 'generic/platform=iOS' -archivePath "$out" \
  -derivedDataPath "$PWD/build/ipad-archive-derived" -disableAutomaticPackageResolution \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY= DEVELOPMENT_TEAM= \
  COMPILER_INDEX_STORE_ENABLE=NO archive
./Tools/verify-ipad-archive.py --negative-tests "$out"
printf 'Verified unsigned engineering archive (not an IPA): %s\n' "$out"
