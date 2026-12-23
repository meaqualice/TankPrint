#!/bin/bash
# Compile only. Never boot a simulator, launch the app or contact a printer.
set -euo pipefail
cd "$(dirname "$0")/.."
for sdk in iphonesimulator iphoneos; do
  xcodebuild -project TankPrintiPad.xcodeproj -scheme TankPrintiPad \
    -configuration Release -sdk "$sdk" -derivedDataPath "$PWD/build/ipad-$sdk" \
    CODE_SIGNING_ALLOWED=NO "$@" build
done
