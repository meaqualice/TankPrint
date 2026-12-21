#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/modules
cp -R Resources/*.lproj build/
xcrun swiftc -O -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
  -module-cache-path "$PWD/build/modules" -import-objc-header Sources/Printing.h \
  Sources/{Localization,Core,DuplexPlanner,PrintResources,Word,Printers,Capabilities,Jobs,Studio,WorkspaceContext,DocumentSession,QueueService,PrintJobManager,DuplexRecovery,DuplexContinuation,BackgroundRead,Updates,Workspace,PrintingTools}.swift Tests/Benchmark.swift -lcups -o build/benchmark
result=$(mktemp "$PWD/build/print-metrics.XXXXXX")
trap 'rm -f "$result"' EXIT
echo "dpi duplex copies sheets peakRSS_bytes pdf_bytes seconds peak_temp_bytes estimated_bytes source_faces written_faces main_gap_ms cancel_ms"
for dpi in 300 600; do
  for duplex in 0 1; do
    for copies in 1 99; do
      build/benchmark "$dpi" "$duplex" "$copies" -interfaceLanguage zh-Hans | tee -a "$result"
    done
  done
done
echo "case pages first_preview_ms max_main_tick_gap_ms total_ms peakRSS_bytes full_plans"
for scenario in pdf photos queue; do
  build/benchmark preview "$scenario" -interfaceLanguage zh-Hans
done

python3 - "$result" <<'CHECK'
import sys

# Same-host regression gates for the built-in 32-page fixture only.
runs = {}
mib = 1024 * 1024
with open(sys.argv[1]) as stream:
    for row in stream:
        dpi, manual, copies, sheets, rss, pdf, seconds, disk, budget, rendered, written, gap, cancel = map(float, row.split())
        key = int(dpi), int(manual), int(copies)
        if not (rendered == 32 and written == 32 * (copies if manual else 1)
                and sheets == copies * (16 if manual else 32)
                and 0 < rss <= 192 * mib and 0 < pdf <= disk <= min(64 * mib, budget)
                and 0 < seconds <= 15 and 0 < gap <= 150 and 0 <= cancel <= 500):
            sys.exit(f"Preparation outside benchmark limits: {row}")
        runs[key] = rss, seconds
for dpi in (300, 600):
    for manual in (0, 1):
        base, elapsed = runs[dpi, manual, 1]
        expanded, duration = runs[dpi, manual, 99]
        if expanded > base + 48 * mib or duration > elapsed * 4 + 1:
            sys.exit(f"Copy expansion regression: {dpi=} {manual=}")
print("PASS P2 preparation limits: output, source reuse, RSS, disk, time, main actor and cancellation")
CHECK
