#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
[[ "${1:?Pass the release tag}" == "v$version" ]] || {
  echo "Expected tag v$version from Info.plist" >&2
  exit 1
}
./build.sh universal
cd build
archive="TankPrint-$version-macOS-universal.zip"
ditto -c -k --keepParent TankPrint.app "$archive"
shasum -a 256 "$archive" > SHA256SUMS.txt
shasum -a 256 -c SHA256SUMS.txt
check=$(mktemp -d "${TMPDIR:-/tmp}/TankPrint.XXXXXX")
ditto -x -k "$archive" "$check"
app="$check/TankPrint.app"
codesign --verify --strict --all-architectures "$app"
xcrun lipo "$app/Contents/MacOS/TankPrint" -verify_arch arm64
xcrun lipo "$app/Contents/MacOS/TankPrint" -verify_arch x86_64
[[ $(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist") == "$version" ]]
for item in TankPrint.icns Word.applescript {en,zh-Hans}.lproj/{InfoPlist,Localizable}.strings; do
  test -s "$app/Contents/Resources/$item"
done
