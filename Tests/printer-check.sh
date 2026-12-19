#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
xcrun swiftc -module-cache-path "$PWD/build/modules" -import-objc-header Sources/Printing.h Sources/{Localization,Core,Word,Printers,Capabilities}.swift Tests/PrinterCheck.swift -lcups -o build/printer-check
