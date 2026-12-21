#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p build/modules
export CLANG_MODULE_CACHE_PATH="$PWD/build/modules"
common=(-O -parse-as-library -swift-version 5 -module-cache-path "$CLANG_MODULE_CACHE_PATH")
flags=("${common[@]}" -target "$(uname -m)-apple-macosx14.0")
if [[ "${1:-}" == test ]]; then
  cp -R Resources/*.lproj build/
  xcrun swiftc "${flags[@]}" Sources/Localization.swift Sources/Word.swift Sources/Core.swift Sources/DuplexPlanner.swift Sources/PrintResources.swift Tests/Test.swift -o build/check
  build/check
  # Standalone physical oracle, with no application sources or CUPS transport.
  xcrun swiftc "${flags[@]}" Tests/{PhysicalPrinterSimulator,PhysicalPrinterPDF,PhysicalPrinterCheck}.swift -o build/physical-printer
  build/physical-printer
  python3 Tools/DuplexSimulator/build.py
  node Tools/DuplexSimulator/check.js
  xcrun swiftc "${flags[@]}" -D PLANNER_CHECK Sources/{Localization,Word,Core,DuplexPlanner,PrintResources}.swift Tests/{PhysicalPrinterSimulator,PhysicalPrinterPDF,PhysicalPrinterCheck,DuplexPlannerCheck}.swift -o build/planner-check
  build/planner-check
  xcrun swiftc "${flags[@]}" Sources/Localization.swift Sources/Word.swift Sources/Core.swift Sources/DuplexPlanner.swift Sources/PrintResources.swift Sources/Studio.swift Sources/WorkspaceContext.swift Sources/DocumentSession.swift Sources/QueueService.swift Sources/PrintJobManager.swift Sources/DuplexRecovery.swift Sources/DuplexContinuation.swift Sources/BackgroundRead.swift Sources/Updates.swift Sources/Workspace.swift Sources/PrintingTools.swift Sources/Jobs.swift Sources/Printers.swift Sources/Capabilities.swift -import-objc-header Sources/Printing.h -lcups Tests/Sample.swift Tests/PrintResourcesCheck.swift Tests/Workflow.swift Tests/DuplexSafety.swift Tests/DuplexRecoveryCheck.swift Tests/DuplexContinuationCheck.swift Tests/PhysicalPrinterSimulator.swift Tests/Reliability.swift Tests/PhysicalPrinterPDF.swift Tests/DuplexLayoutCheck.swift Tests/VirtualQueue.swift Tests/Responsiveness.swift Tests/SessionBoundaries.swift Tests/ToolsCheck.swift Tests/WorkspaceCheck.swift -o build/sample
  build/sample -interfaceLanguage zh-Hans
  python3 Tests/virtual-queue.py ./build/sample
  python3 Tests/fixture.py
  cp Resources/Word.applescript build/Word.applescript
  xcrun swiftc "${flags[@]}" Sources/Localization.swift Sources/Core.swift Sources/Word.swift Sources/DuplexPlanner.swift Sources/PrintResources.swift Tests/WordCheck.swift -o build/word-check
  build/word-check -interfaceLanguage zh-Hans
  bash Tests/printer-check.sh
  build/printer-check
  xcrun swiftc "${flags[@]}" -import-objc-header Sources/Printing.h Sources/{Localization,Core,Word,Printers,Capabilities}.swift Tests/LocalizationCheck.swift -lcups -o build/check-language
  build/check-language
  xcrun swiftc "${flags[@]}" Sources/Updates.swift Tests/UpdateCheck.swift -o build/update-check
  build/update-check
  exit
fi
app=build/TankPrint.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
binary="$app/Contents/MacOS/TankPrint"
sources=(-import-objc-header Sources/Printing.h Sources/*.swift -lcups)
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
