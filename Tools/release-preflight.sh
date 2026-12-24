#!/bin/bash
# Nonpublishing gate. Build local packages through the real release path, then
# check exact rejection reasons using disposable copies of the verified assets.
# No tag, release, credentials, network check, or physical printer is required.
set -euo pipefail
cd "$(dirname "$0")/.."
export CUPS_SERVER=127.0.0.1:1
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
if [[ $# -gt 1 ]]; then echo "Usage: $0 [vMAJOR.MINOR.PATCH]" >&2; exit 2; fi
candidate=${1:-v$version}
if [[ "$candidate" != "v$version" ]]; then
  echo "Expected tag v$version from Info.plist; candidate does not match" >&2
  exit 1
fi
base="TankPrint-$version-macOS-universal"
scratch=$(mktemp -d "${TMPDIR:-/tmp}/TankPrint-preflight.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

expect_rejection() {
  local expected="$1"; shift
  if "$@" >"$scratch/rejection.log" 2>&1; then
    echo "FAIL: accepted input that should have been rejected ($expected)" >&2
    return 1
  fi
  if ! grep -Fq -- "$expected" "$scratch/rejection.log"; then
    echo "FAIL: wrong rejection (expected $expected)" >&2
    cat "$scratch/rejection.log" >&2
    return 1
  fi
  echo "PASS rejected: $expected"
}

wrong=v0.0.0
if [[ "$wrong" == "v$version" ]]; then wrong=v0.0.1; fi
expect_rejection "Expected tag v$version" ./Tools/package.sh "$wrong"
./Tests/update-check.sh
# Valid case: build the two architectures, create the ZIP and DMG and verify
# their real manifests, signatures, payloads and install layout.
./Tools/package.sh "$candidate"

assets="$scratch/assets"
mkdir "$assets"
cp "build/$base.zip" "build/$base.dmg" build/SHA256SUMS.txt "$assets/"
for file in "$base.zip" "$base.dmg" SHA256SUMS.txt; do
  mv "$assets/$file" "$scratch/omitted"
  expect_rejection "Missing or empty release asset: $file" ./Tools/verify-release.sh "$assets"
  mv "$scratch/omitted" "$assets/$file"
done
# Alter a byte in the disposable payload, not its recorded digest or the
# positive artifact. Assert the verifier rejects before it tries to extract.
printf 'tampered\n' >>"$assets/$base.zip"
expect_rejection "Release checksum mismatch" ./Tools/verify-release.sh "$assets"
echo "PASS nonpublishing release preflight v$version"
