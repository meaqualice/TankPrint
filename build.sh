#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p build/modules
export CLANG_MODULE_CACHE_PATH="$PWD/build/modules"
common=(-O -parse-as-library -swift-version 5 -module-cache-path "$CLANG_MODULE_CACHE_PATH")
flags=("${common[@]}" -target "$(uname -m)-apple-macosx14.0")
if [[ "${1:-}" == test ]]; then
  cp -R Resources/*.lproj build/
  # Gate: Shared must typecheck standalone without Printing.h, libcups, Word or macOS UI.
  xcrun swiftc "${flags[@]}" -typecheck Sources/Shared/*.swift
  xcrun swiftc "${flags[@]}" Sources/Shared/{Localization,Platform,Core,DuplexPlanner,PrintResources}.swift Sources/macOS/Word.swift Tests/Test.swift -o build/check
  build/check
  ./Tests/airprint-check.sh
  # Standalone physical oracle, with no application sources or CUPS transport.
  xcrun swiftc "${flags[@]}" Tests/{PhysicalPrinterSimulator,PhysicalPrinterPDF,PhysicalPrinterCheck}.swift -o build/physical-printer
  build/physical-printer
  python3 Tools/DuplexSimulator/build.py
  node Tools/DuplexSimulator/check.js
  xcrun swiftc "${flags[@]}" -D PLANNER_CHECK Sources/Shared/{Localization,Platform,Core,DuplexPlanner,PrintResources}.swift Sources/macOS/Word.swift Tests/{PhysicalPrinterSimulator,PhysicalPrinterPDF,PhysicalPrinterCheck,DuplexPlannerCheck}.swift -o build/planner-check
  build/planner-check
  xcrun swiftc "${flags[@]}" Sources/Shared/*.swift Sources/macOS/{Word,PrintersCUPS,JobsCUPS,QueueServiceMac,Studio,Workspace}.swift -import-objc-header Sources/macOS/Printing.h -lcups Tests/Sample.swift Tests/PrintResourcesCheck.swift Tests/Workflow.swift Tests/DuplexSafety.swift Tests/DuplexRecoveryCheck.swift Tests/DuplexContinuationCheck.swift Tests/PhysicalPrinterSimulator.swift Tests/Reliability.swift Tests/PhysicalPrinterPDF.swift Tests/DuplexLayoutCheck.swift Tests/VirtualQueue.swift Tests/Responsiveness.swift Tests/SessionBoundaries.swift Tests/ToolsCheck.swift Tests/WorkspaceCheck.swift -o build/sample
  build/sample -interfaceLanguage zh-Hans
  python3 Tests/virtual-queue.py ./build/sample
  python3 Tests/fixture.py
  cp Resources/Word.applescript build/Word.applescript
  xcrun swiftc "${flags[@]}" Sources/Shared/{Localization,Platform,Core,DuplexPlanner,PrintResources}.swift Sources/macOS/Word.swift Tests/WordCheck.swift -o build/word-check
  build/word-check -interfaceLanguage zh-Hans
  # Exercise the optional Word smoke entry through fakes only, even on machines with Word.
  python3 Tests/word-smoke-offline.py
  bash Tests/printer-check.sh
  build/printer-check
  xcrun swiftc "${flags[@]}" -import-objc-header Sources/macOS/Printing.h Sources/Shared/{Localization,Platform,Core,PrinterModels,Capabilities}.swift Sources/macOS/{Word,PrintersCUPS}.swift Tests/LocalizationCheck.swift -lcups -o build/check-language
  build/check-language
  ./Tests/update-check.sh
  exit
fi
app=build/TankPrint.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
binary="$app/Contents/MacOS/TankPrint"
sources=(-import-objc-header Sources/macOS/Printing.h Sources/Shared/*.swift Sources/macOS/*.swift -lcups)
if [[ "${1:-}" == universal ]]; then
  for arch in arm64 x86_64; do
    xcrun swiftc "${common[@]}" -target "$arch-apple-macosx14.0" "${sources[@]}" -o "build/TankPrint-$arch"
  done
  xcrun lipo -create build/TankPrint-arm64 build/TankPrint-x86_64 -output "$binary"
  xcrun lipo "$binary" -verify_arch arm64
  xcrun lipo "$binary" -verify_arch x86_64
else
  xcrun swiftc "${flags[@]}" "${sources[@]}" -o "$binary"
fi
mkdir -p build/TankPrint.iconset
xcrun swift -module-cache-path "$CLANG_MODULE_CACHE_PATH" Tools/Icon.swift
cp -R Resources/*.lproj "$app/Contents/Resources/"
cp Resources/Word.applescript "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
