#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
[[ "${1:?Pass the release tag}" == "v$version" ]] || {
  echo "Expected tag v$version from Info.plist" >&2
  exit 1
}
./build.sh universal
base="TankPrint-$version-macOS-universal"
stage=$(mktemp -d "${TMPDIR:-/tmp}/TankPrint-stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto build/TankPrint.app "$stage/TankPrint.app"
ln -s /Applications "$stage/Applications"
hdiutil create -ov -format UDZO -fs HFS+ -volname "TankPrint $version" \
  -srcfolder "$stage" "build/$base.dmg"
(
  cd build
  ditto -c -k --keepParent TankPrint.app "$base.zip"
  shasum -a 256 "$base.zip" "$base.dmg" > SHA256SUMS.txt
)
./Tools/verify-release.sh
