#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
xcrun swiftc -module-cache-path "$PWD/build/modules" -import-objc-header Sources/macOS/Printing.h Sources/Shared/{Localization,Platform,Core,PrinterModels,Capabilities}.swift Sources/macOS/{Word,PrintersCUPS}.swift Tests/PrinterCheck.swift -lcups -o build/printer-check
