#!/bin/bash
# Verify both downloadable formats in temporary locations. Never install over an existing app.
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
base="TankPrint-$version-macOS-universal"
assets=$(cd "${1:-build}" && pwd)
# Fail before unpacking or mounting anything if the downloadable set is
# incomplete or either package differs from its exact expected manifest.
for asset in "$base.zip" "$base.dmg" SHA256SUMS.txt; do
  if [[ ! -f "$assets/$asset" || ! -s "$assets/$asset" ]]; then
    echo "Missing or empty release asset: $asset" >&2
    exit 1
  fi
done
if ! (cd "$assets" && shasum -a 256 "$base.zip" "$base.dmg" | cmp -s - SHA256SUMS.txt); then
  echo "Release checksum mismatch: $base.zip or $base.dmg" >&2
  exit 1
fi
check=$(mktemp -d "${TMPDIR:-/tmp}/TankPrint-check.XXXXXX")
mounted=false
cleanup() {
  if "$mounted"; then hdiutil detach "$check/volume" || return 1; fi
  rm -rf "$check"
}
trap cleanup EXIT
verify_app() {
  local app="$1"
  codesign --verify --strict --all-architectures "$app"
  xcrun lipo "$app/Contents/MacOS/TankPrint" -verify_arch arm64
  xcrun lipo "$app/Contents/MacOS/TankPrint" -verify_arch x86_64
  test -z "$(find "$app" \( -name '*DuplexSimulator*' -o -name '*.html' \) -print)"
  cmp Info.plist "$app/Contents/Info.plist"
  test -s "$app/Contents/Resources/TankPrint.icns"
  for item in Word.applescript {en,zh-Hans}.lproj/{InfoPlist,Localizable}.strings; do
    cmp "Resources/$item" "$app/Contents/Resources/$item"
  done
}
ditto -x -k "$assets/$base.zip" "$check/unzip"
verify_app "$check/unzip/TankPrint.app"
hdiutil verify "$assets/$base.dmg"
mkdir "$check/volume" "$check/Applications"
hdiutil attach -readonly -nobrowse -mountpoint "$check/volume" "$assets/$base.dmg"
mounted=true
[[ $(readlink "$check/volume/Applications") == /Applications ]]
ditto "$check/volume/TankPrint.app" "$check/Applications/TankPrint.app"
hdiutil detach "$check/volume"
mounted=false
verify_app "$check/Applications/TankPrint.app"
diff -qr "$check/unzip/TankPrint.app" "$check/Applications/TankPrint.app"
echo "PASS $version ZIP and DMG, SHA-256, Applications link, isolated copy, signatures, architectures and resources"
