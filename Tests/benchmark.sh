#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p build/modules
cp -R Resources/*.lproj build/
xcrun swiftc -O -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
  -module-cache-path "$PWD/build/modules" -import-objc-header Sources/Printing.h \
  Sources/{Localization,Core,DuplexPlanner,Word,Printers,Capabilities,Jobs,Studio,WorkspaceContext,DocumentSession,QueueService,PrintJobManager,BackgroundRead,Updates,Workspace,PrintingTools}.swift Tests/Benchmark.swift -lcups -o build/benchmark
echo "dpi duplex copies sheets peakRSS_bytes pdf_bytes seconds"
for dpi in 300 600; do
  for duplex in 0 1; do
    for copies in 1 99; do
      build/benchmark "$dpi" "$duplex" "$copies" -interfaceLanguage zh-Hans
    done
  done
done
echo "case pages first_preview_ms max_main_tick_gap_ms total_ms peakRSS_bytes full_plans"
for scenario in pdf photos queue; do
  build/benchmark preview "$scenario" -interfaceLanguage zh-Hans
done
