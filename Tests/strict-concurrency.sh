#!/bin/bash
# Typecheck the shipping sources, not a subset or a mocked host build. The
# project currently uses Swift 5 language mode; warnings must still fail CI.
set -euo pipefail
cd "$(dirname "$0")/.."
cache="$PWD/build/strict-modules"
mkdir -p "$cache"
common=(-swift-version 5 -parse-as-library -strict-concurrency=complete -warnings-as-errors -typecheck -module-cache-path "$cache")
arch=$(uname -m)
xcrun swiftc -version
xcrun --sdk macosx swiftc "${common[@]}" -sdk "$(xcrun --sdk macosx --show-sdk-path)" \
  -target "$arch-apple-macosx14.0" -import-objc-header Sources/macOS/Printing.h \
  Sources/Shared/*.swift Sources/macOS/*.swift
echo 'PASS strict concurrency: macOS application'
xcrun --sdk iphonesimulator swiftc "${common[@]}" -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -target "$arch-apple-ios17.0-simulator" Sources/Shared/*.swift Sources/iPadOS/*.swift
echo 'PASS strict concurrency: iPadOS application'
