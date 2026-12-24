#!/bin/bash
# Use an isolated mock URLProtocol for negative cases, not public GitHub.
# Each process uses the real language table without writing app preferences.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/modules
cp -R Resources/*.lproj build/
xcrun swiftc -O -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
  -module-cache-path "$PWD/build/modules" Sources/Shared/{Localization,Updates}.swift Tests/UpdateCheck.swift -o build/update-check
build/update-check
for lang in en zh-Hans; do build/update-check --state -interfaceLanguage "$lang"; done
