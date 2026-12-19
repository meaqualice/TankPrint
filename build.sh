#!/bin/bash
set -eu
cd "$(dirname "$0")"
mkdir -p build/modules
export CLANG_MODULE_CACHE_PATH="$PWD/build/modules"
flags=(-O -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$CLANG_MODULE_CACHE_PATH")
if [[ "${1:-}" == test ]]; then
  cp -R Resources/*.lproj build/
  xcrun swiftc "${flags[@]}" Sources/Localization.swift Sources/Word.swift Sources/Core.swift Tests/Test.swift -o build/check
  build/check
  xcrun swiftc "${flags[@]}" Sources/Localization.swift Sources/Word.swift Sources/Core.swift Sources/Studio.swift Sources/PrintingTools.swift Sources/Jobs.swift Sources/Printers.swift Sources/Capabilities.swift -import-objc-header Sources/Printing.h -lcups Tests/Sample.swift Tests/Workflow.swift Tests/ToolsCheck.swift -o build/sample
  build/sample -interfaceLanguage zh-Hans
  python3 Tests/fixture.py
  cp Resources/Word.applescript build/Word.applescript
  xcrun swiftc "${flags[@]}" Sources/Localization.swift Sources/Core.swift Sources/Word.swift Tests/WordCheck.swift -o build/word-check
  build/word-check -interfaceLanguage zh-Hans
  bash Tests/printer-check.sh
  build/printer-check
  xcrun swiftc "${flags[@]}" -import-objc-header Sources/Printing.h Sources/{Localization,Core,Word,Printers,Capabilities}.swift Tests/LocalizationCheck.swift -lcups -o build/check-language
  build/check-language
  exit
fi
app=build/TankPrint.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
xcrun swiftc "${flags[@]}" -import-objc-header Sources/Printing.h Sources/*.swift -lcups -o "$app/Contents/MacOS/TankPrint"
mkdir -p build/TankPrint.iconset
xcrun swift -module-cache-path "$CLANG_MODULE_CACHE_PATH" Tools/Icon.swift
cp -R Resources/*.lproj "$app/Contents/Resources/"
cp Resources/Word.applescript "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
