#!/bin/bash
# Build the iPad model and actual AirPrint backend on the host, without
# UIKit, a live driver, libcups, a simulator runtime or any network access.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/modules
xcrun swiftc -swift-version 5 -parse-as-library -D AIRPRINT_TEST \
  -module-cache-path "$PWD/build/modules" -target "$(uname -m)-apple-macosx14.0" \
  Sources/Shared/*.swift Sources/iPadOS/{AirPrintPlan,AirPrintTransport,Diagnostics,DocumentImporter,iPadModel}.swift \
  Tests/{PhysicalPrinterPDF,AirPrintResources,PNGResources,AirPrintCheck}.swift -o build/airprint-check
root=$(mktemp -d "$PWD/build/AirPrintTests.XXXXXX")
trap 'rm -rf "$root"' EXIT
mkdir -p "$root/Library/Caches" "$root/tmp"
CFFIXED_USER_HOME="$root" TMPDIR="$root/tmp/" ./build/airprint-check
export CFFIXED_USER_HOME="$root" TMPDIR="$root/tmp/"
./build/airprint-check --fixtures "$root"
./build/airprint-check --large "$root"
./build/airprint-check --preview-large "$root"
./build/airprint-check --photo "$root"

cp Tests/Fixtures/TankPrint-24MP.heic "$root/24MP.heic"
for scenario in --png-fixtures --png-profile --png --png-alpha --heic; do
  ./build/airprint-check "$scenario" "$root"
done
