<p align="center"><img src="docs/icon.png" width="96" alt="TankPrint icon"></p>

# TankPrint

[简体中文](README.md) · **English** · **Public stable release [v0.7.4](https://github.com/meaqualice/TankPrint/releases/tag/v0.7.4)** · macOS 14+ / iPadOS 17+ (source) · [MITNC-1.0](LICENSE)

TankPrint is a native Apple-platform printing tool for cross-document page selection, layout preview, imposition, PDF export and duplex printing. It uses existing CUPS queues on macOS and system AirPrint on iPadOS. No replacement driver is required; available settings depend on the printer's capabilities.

![Main window showing four pages per side](docs/screenshots/screen-en-main.png)

## Download and install

- **macOS (Apple Silicon / Intel):** [Download DMG](https://github.com/meaqualice/TankPrint/releases/download/v0.7.4/TankPrint-0.7.4-macOS-universal.dmg) or [ZIP](https://github.com/meaqualice/TankPrint/releases/download/v0.7.4/TankPrint-0.7.4-macOS-universal.zip), then move TankPrint.app to Applications.
- **iPadOS:** build TankPrintiPad.xcodeproj in Xcode. Source only; no signed package or TestFlight distribution yet.
- The macOS package is ad hoc signed and not notarized by Apple. macOS may block it. Download the matching [SHA256SUMS.txt](https://github.com/meaqualice/TankPrint/releases/download/v0.7.4/SHA256SUMS.txt) and run the appropriate command in the download folder:

```sh
grep 'macOS-universal\.dmg$' SHA256SUMS.txt | shasum -a 256 -c -
grep 'macOS-universal\.zip$' SHA256SUMS.txt | shasum -a 256 -c -
```

Use Check for Updates… to find the [latest stable GitHub release](https://github.com/meaqualice/TankPrint/releases/latest). Finish pending print jobs before replacing the app. Legacy v1 manual-duplex records cannot be resumed or converted.

## Current features

- **Import and layout:** PDFs and images including JPEG, PNG and HEIC. macOS also converts DOCX through Word or LibreOffice (convert to PDF first on iPad). Cross-file page selection, up to 25 pages per side, booklets, repeat-page layout, margins, presets and PDF export.
- **Printing and recovery:** simplex, automatic and manual duplex, per-file blank padding and multiple copies. Resume an interrupted task or rebuild both sides of an individual damaged sheet. Two-pass iPad manual duplex uses direct AirPrint.
- **macOS Quick Print:** independent drafts in the main and Quick Print windows, the system PDF menu and keyboard shortcuts.
- **Performance and reliability:** background preflight and previews, cancellation and stale-result protection, and disk budgeting. macOS simplex and automatic duplex validate printer fingerprints and unique job identity. Full-resolution JPEG and supported 8-bit SDR PNG preserve color and orientation, including alpha transparency in PNG; other encodings keep their previous path.
- **Privacy:** conversion and layout run locally. Both platforms offer redacted diagnostic previews and exports; restorable preset backups require separate consent. The interface supports English and Simplified Chinese.

## Development progress: v0.8.0 (build 18, unreleased)

- **Word (P2-3):** Word 16.108.2 resumed local PDF export after a normal quit and relaunch, without updating Word or expanding permissions; the default printer configuration matched its original state after diagnosis. Actual Word and LibreOffice exports of the same synthetic fixtures both produced two pages; fonts, cross-page tables, formula ink and review markers passed inspection, with rendering differences retained. The internal root cause is unknown. If -1708 recurs, save your documents, quit Word completely with ⌘Q, and explicitly retry in TankPrint. It never quits Word or switches engines automatically.
- **iPadOS (M4):** AppIcon, bilingual offline privacy disclosure, export-compliance configuration and unsigned device archive passed engineering checks. Rotation, compact split-width layout, large-document previews, first-time printer selection, offline reconnection and error messages are implemented. All five simulator UI tests passed, including an actual 367pt window; genuine two-app side-by-side tiling remains unverified.
- **Verification:** Local paperless regression returned 139 PASS entries and all ten simulated Word smoke tests passed. Strict concurrency checks on both platforms, dual-SDK iPad builds and macOS universal-package preflight passed. Physical iPad/printer tests, Apple signing/notarization and TestFlight distribution remain open. No physical print jobs were submitted.

[Full candidate verification](docs/v0.8.0-candidate.md) · [Word verification](docs/docx-v080.md) · [Roadmap](TODO.md)

## Usage and known limits

- Choose **Try 32-Page Sample**, then press ⌘S to export a PDF without sending a print job. Use ⌘P to review paper, copies, page order and binding before printing. If receipt or sheet count is uncertain, check the printer and job status before resending.
- The iPad system AirPrint panel is for single-pass jobs only. The prepared PDF already includes all copies: keep one copy and all pages in the panel, and verify the printer.
- The public v0.7.4 package does not include the recovery workflow above. If conversion fails, explicitly choose Use LibreOffice and review fonts, formulas, revisions and page breaks. Broad disk access is not needed. [v0.7.4 release verification](docs/v0.7.4-verification.md)

## Build and test

Requires Xcode with the macOS and iOS SDKs, Python 3 and Node.js 18+. Tests use synthetic PDFs and simulated queues without sending jobs to physical printers.

```sh
git clone https://github.com/meaqualice/TankPrint.git
cd TankPrint
export CUPS_SERVER=127.0.0.1:1
./build.sh test
./Tests/strict-concurrency.sh
./Tests/window-smoke.sh
./Tests/ipad-build.sh
./Tests/ipad-resource-stress.sh    # optional: requires an installed iOS Simulator runtime
./Tools/release-preflight.sh       # local verification, no publication
./build.sh
```

Window tests require a logged-in macOS desktop. See [CI](.github/workflows/ci.yml), [benchmarks](docs/performance.md), [roadmap](TODO.md) and [issue reporting](https://github.com/meaqualice/TankPrint/issues).

## Releases and license

[Latest release notes](docs/releases/v0.7.4.md) · [CHANGELOG](CHANGELOG.md) · [All releases](https://github.com/meaqualice/TankPrint/releases) · [LICENSE](LICENSE)

Licensed under MIT + NO CLAUDE License (MITNC-1.0), a source-available license, not OSI-approved open source. TankPrint is independently developed and not affiliated with printer manufacturers.

Thanks to [yasasalwis/macos-manual-duplex](https://github.com/yasasalwis/macos-manual-duplex), [MacroModel/macos-manual-duplex](https://github.com/MacroModel/macos-manual-duplex), [HP_Smart_Tank_500_MacOS](https://github.com/aff1dav1t/HP_Smart_Tank_500_MacOS), [FlipStack](https://github.com/Abla25/FlipStack) and [quickprint](https://github.com/Pompe11/quickprint) for inspiration.
