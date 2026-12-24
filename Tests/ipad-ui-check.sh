#!/bin/bash
# Real iPad Simulator UI/ink checks, with no real printer or system print panel.
# A brand-new simulator is the only device that may be configured or removed.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p "$PWD/build"
root=$(mktemp -d "$PWD/build/M4UI.XXXXXXXX")
sim=''
cleanup() {
  if [[ -n "$sim" ]]; then
    xcrun simctl shutdown "$sim" >/dev/null 2>&1 || true
    xcrun simctl delete "$sim" >/dev/null 2>&1 || true
  fi
  if [[ -d "$root/DerivedData" ]]; then rm -rf -- "$root/DerivedData"; fi
  echo "M4 UI results: $root/Tests.xcresult"
}
trap cleanup EXIT
spec=$(xcrun simctl list runtimes -j | python3 -c '
import json,sys
for r in sorted(json.load(sys.stdin)["runtimes"],key=lambda r:tuple(map(int,r["version"].split("."))),reverse=True):
    if not r["isAvailable"] or not r["name"].startswith("iOS ") or int(r["version"].split(".")[0])<17: continue
    ipads=[d for d in r.get("supportedDeviceTypes",[]) if d["name"].startswith("iPad")]
    if ipads:
        # Large canvases make rotation widths and a real manual resize measurable.
        p=next((d for d in ipads if "13-inch" in d["name"]),ipads[0])
        print(r["identifier"],p["identifier"]); break
else: sys.exit("An iOS 17+ Simulator runtime with an iPad profile is required.")
')
read -r runtime profile <<< "$spec"
sim=$(xcrun simctl create "TankPrint-M4UI-$(uuidgen)" "$profile" "$runtime")
echo "M4 no-paper UI: $profile / $runtime / $sim"
xcrun simctl boot "$sim"; xcrun simctl bootstatus "$sim" -b
xcodebuild -project TankPrintiPad.xcodeproj -scheme TankPrintiPadUI -configuration Debug \
  -destination "platform=iOS Simulator,id=$sim" -parallel-testing-enabled NO \
  -test-timeouts-enabled YES -default-test-execution-time-allowance 300 \
  -derivedDataPath "$root/DerivedData" -resultBundlePath "$root/Tests.xcresult" \
  -testLanguage en -testRegion US test
