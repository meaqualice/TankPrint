#!/bin/bash
# Optional runtime test (not a print job). Create a disposable iPad simulator;
# never select, erase, or shut down the user's simulators or physical devices.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/modules
scratch=$(mktemp -d "$PWD/build/iPadResourceTests.XXXXXX")
device=''
cleanup() {
  if [[ -n "$device" ]]; then
    xcrun simctl shutdown "$device" >/dev/null 2>&1 || true
    xcrun simctl delete "$device" >/dev/null 2>&1 || true
  fi
  rm -rf "$scratch"
}
trap cleanup EXIT
spec=$(xcrun simctl list runtimes -j | python3 -c '
import json,sys
for r in sorted(json.load(sys.stdin)["runtimes"],key=lambda r:tuple(int(v) for v in r["version"].split(".")),reverse=True):
    if not r["isAvailable"] or not r["name"].startswith("iOS "): continue
    devices=[d for d in r.get("supportedDeviceTypes",[]) if d["name"].startswith("iPad")]
    if not devices: continue
    # Prefer the lowest supported entry iPad; simulator RAM is still host RAM.
    d=next((d for d in devices if d["name"]=="iPad (8th generation)"),
      next((d for d in devices if d["name"]=="iPad (9th generation)"),devices[-1]))
    print(r["identifier"],d["identifier"]); break
else: sys.exit("Install an iOS Simulator runtime with an iPad profile first.")
')
read -r runtime profile <<< "$spec"
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
target="$(uname -m)-apple-ios17.0-simulator"
bin="$scratch/airprint-resources"
xcrun --sdk iphonesimulator swiftc -swift-version 5 -parse-as-library -D AIRPRINT_TEST -target "$target" -sdk "$sdk" \
  -module-cache-path "$PWD/build/modules" Sources/Shared/*.swift \
  Sources/iPadOS/{AirPrintPlan,AirPrintTransport,Diagnostics,DocumentImporter,iPadModel}.swift \
  Tests/{AirPrintResources,PNGResources,AirPrintResourceMain}.swift -o "$bin"
device=$(xcrun simctl create "TankPrint-NoPaper-$(uuidgen)" "$profile" "$runtime")
echo "No-paper resource test: $profile / $runtime"
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
# Each sample runs in a fresh process with an independent peak RSS threshold.
cp Tests/Fixtures/TankPrint-24MP.heic "$scratch/24MP.heic"
for scenario in --fixtures --large --large --preview-large --photo --photo --photo --png-fixtures --png-profile --png --png-alpha --heic --png --png-alpha --heic; do
  SIMCTL_CHILD_CUPS_SERVER=127.0.0.1:1 xcrun simctl spawn "$device" "$bin" "$scenario" "$scratch"
done
