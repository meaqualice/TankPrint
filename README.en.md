<p align="center"><img src="docs/icon.png" width="96" alt="TankPrint icon"></p>

# TankPrint

[简体中文](README.md) · **English** · [Download v0.7.2](https://github.com/meaqualice/TankPrint/releases/tag/v0.7.2) · macOS 14+ · iPadOS 17+ (Source) · [MITNC-1.0](LICENSE)

Queue PDFs, photos and Word documents, select pages across files, preview the layout and print or export a PDF. TankPrint uses your existing macOS print queues. Available features depend on the capabilities reported by CUPS and the printer.

![Print Documents showing four original pages on one side](docs/screenshots/screen-en-main.png)

The built-in sample works offline. The printer in these screenshots was unreachable, so the app is showing the options reported by the local queue.

## Install and update

1. Download the universal **DMG** from [GitHub Releases](https://github.com/meaqualice/TankPrint/releases/latest). Open it, drag TankPrint to Applications and eject the disk image. Alternatively, unzip the universal ZIP and move TankPrint.app to Applications. You only need one format.
2. Open TankPrint. For DOCX files, install [Microsoft Word](https://www.microsoft.com/microsoft-365/word) or [LibreOffice](https://www.libreoffice.org/download/download-libreoffice/). PDFs and images work without either converter.
3. Choose **TankPrint → Check for Updates…** or **Settings → Software updates** to check the latest stable GitHub release. A newer version opens from a link in Settings. Finish any pending print jobs and export drafts you need to keep, then quit TankPrint before replacing the app.

**If upgrading from v0.6.x or earlier, finish pending manual duplex jobs in the old app first.** TankPrint retains v1 records but cannot resume or convert them. Version 0.7.2 reads v2 jobs from 0.7.0 and 0.7.1. After saving a checkpoint, finish the job in a version that supports checkpoints.

This build is ad hoc signed and has not been notarized by Apple. macOS may block it. You can also [build from source](#build-and-test). Both architecture slices are checked during packaging. Intel hardware and a clean installation on a fresh Mac have not been tested.

To verify a download, put the package and `SHA256SUMS.txt` from the same release in one folder. Run the line for the file you downloaded in that folder.

```sh
grep 'macOS-universal\.dmg$' SHA256SUMS.txt | shasum -a 256 -c -
grep 'macOS-universal\.zip$' SHA256SUMS.txt | shasum -a 256 -c -
```

## Try a layout without printing

1. Choose **Try 32-Page Sample** in the empty workspace.
2. Expand **Advanced** and choose 4 pages per side. You should see 8 output sides. Turn on cell borders to include them in the PDF. Layout guides are preview-only.
3. Open **Thumbnails**. Switch between **Pages** and **Sides**. Click a page to jump to it, Command-click to select multiple pages, Shift-click to select a range or right-click to exclude a page. The range field stays in sync.
4. Press **⌘S** to export one copy. Exporting does not create a print job. Normal layouts omit print-only duplex padding, reverse order and back rotation. Booklets keep their imposed spreads and blank cells.

The app follows the system language by default. Choose English or Simplified Chinese under **Settings → Language / 语言**. Existing preset names are preserved.

## Files, layouts and presets

- If only some files open, review both lists and choose whether to import the successful files. Shift selection follows the source page across reordering and draft restoration.
- Export checks the selected originals before and after rendering. If a PDF or image changes, cancel to reimport or explicitly export the imported copies. DOCX checks remain mandatory. Choose a destination outside the originals in both windows and their drafts.

- Open or drop PDFs, JPEG, PNG, HEIC, TIFF and unencrypted DOCX files. Convert multipage TIFF files to PDF first. Change the file order from the toolbar.
- Page numbers run across files. If the first document has five pages, `4-7` selects its last two pages and the next document’s first two pages. Each file starts on a new sheet. Reordering files keeps selections tied to the original documents.
- Choose 1, 2, 4, 6, 8, 9, 12, 16 or 25 pages per side. Set row or column order, spacing, borders and extra margins within the printable area. **Repeat page** fills each side with copies of one source page.
- **Booklet** pads each file to a multiple of four pages. Fold the landscape sheets in half and use short-edge duplex. For eight pages the outside sheet contains 8 and 1 on the front, 2 and 7 on the back.
- Save paper, color, quality and layout settings as a preset. Use **Presets** to edit, duplicate, reorder or choose a default. Presets can be limited to one queue. Import and export JSON from Settings.

![Quick Print showing the outside spread of a 32-page booklet](docs/screenshots/screen-en-quick.png)

## Quick Print and keyboard shortcuts

Quick Print and the main window keep separate files, selections, copy counts and print settings. Opening Quick Print with an empty queue copies the current draft. Files opened from other apps go to Quick Print. Return to the previous queue to recover an earlier draft. Editing drafts last until the app quits.

To add TankPrint to the macOS PDF menu, move it to its permanent location first, then use Settings. In another app select Print, open the PDF menu and choose TankPrint. Keep the original app at one page per side. Remove the alias in `~/Library/PDF Services` to remove the menu entry.

| Action | Shortcut |
| --- | --- |
| Open, export PDF, review before printing | ⌘O, ⌘S, ⌘P |
| Zoom in, zoom out, fit to window | ⌘+, ⌘−, ⌘0 |
| Previous or next side | ← or ↑, → or ↓ |
| Toggle large preview | Space |
| Refresh queues and jobs | ⌘R |
| Settings | ⌘, |

## Printing and recovery

- Each pass, recovery and retry checks the queue identity and current capabilities before sending. Check the printer and review settings again if paper, margins, media combinations or output options change. The fingerprint uses CUPS identifiers, the device URI and model. Missing identifiers or a mismatch block submission. Replacement devices with identical reported identifiers and addresses may be indistinguishable.
- Open **Print Jobs** from either toolbar to manage both windows by source, even after closing a document window. For an unknown job, refresh manually or choose **Remove Local Copy**. This only removes retry and recovery data. Use **Cancel Job** to request cancellation in the system queue.

- Select a queue before choosing paper, tray, quality, color and duplex options. TankPrint queries CUPS and, where possible, the IPP device. When capabilities are unknown, basic settings and manual duplex remain available. Review adjusted presets after changing queues.
- Check page ranges, sheet counts and warnings before submitting. If an original has changed, remove it and import it again. Missing margins, unlisted media combinations and scaling can affect clipping.
- **Automatic duplex** submits a single job. If the selected edge becomes unavailable, choose manual duplex, one-sided printing or cancel. Cancel keeps the choice and blocks printing. Booklets require manual duplex or automatic short-edge duplex. Each odd-length file is padded so the next file starts on a fresh sheet. Device settings that skip blanks may disrupt this.
- **Manual duplex** prints backs first, then fronts. For eight pages the default top-feed order is 8, 6, 4, 2 followed by 7, 5, 3, 1. Turn the whole stack over once, blank side up. Feed the text’s top edge first for portrait and the left short edge first for landscape and unfolded booklets. Check the input and output tray capacity. Keep pickup order when loading in batches. For bottom feed, reverse only the first pass. All copies are included in each PDF. If every back is padding, only one pass is needed. Check your device’s paper path.
- **Advanced → Blank padding** defaults to fully blank sides. You can add a tiny black square to generated padding for a specific queue. Original white pages, empty cells on otherwise populated sides, previews and exports stay unmarked. If the queue advertises a suitable job option, TankPrint requests that it retain blank pages. The printer may still skip sheets. Check the stack before continuing.
- Finish pending jobs in the old app before upgrading. Old calibrations are retained separately and old pass files cannot be resumed. See the [v0.6.5 instructions](https://github.com/meaqualice/TankPrint/blob/v0.6.5/README.en.md) for that release. Export a four-page direction test PDF under **Manual Duplex** without printing. Reset restores both correction switches to off and padding to blank for the selected queue.
- Open **Reload guide…** in the document window or **Print Jobs**. After the entire stack is out, check the expected sheet and padding counts before continuing once. **Sheet count mismatch** pauses the task across restarts. Refresh the queue and check for jams, missing paper or unfinished work. A shortfall equal to the padding count may indicate skipped blanks. Returning to the guide never submits a job.
- You can cancel preparation and manage submitted jobs in **Print Jobs**. CUPS completion does not establish physical output. Before retrying, check the printer and queue. Retrying repeats the whole pass. An uncertain second pass is never automatically resent.
- In **v0.7.1**, open **Recover sheets…** from the document or Print Jobs once the original job has ended. Enter the last continuously correct position in the original pass, including prior batches. Zero starts over. The full count sends nothing further for that pass. Review the next sheet and remaining positions before sending. Stop if order, orientation or job status is unclear.
- If sheet 3 was damaged but sheet 4 printed correctly, enter 2 for the prefix, 3 for damage and 4 for separately verified good output. Check the copy, file number and both thumbnails. Isolate waste, rebuild both sides on fresh stock and set the replacement aside. Place later batches on top, then turn the whole first-pass stack over. Resume the second pass only on matching first-pass sheets. Insert replacements at the indicated positions and verify the finished stack.
- **Diagnostics** can export a grayscale chart and validate monochrome and 1200 dpi parameters without uploading a document or creating a job. Acceptance does not establish black-only ink use or physical resolution. App-side grayscale and binary rendering use 300 dpi for draft and normal quality, 600 dpi for high quality.

## DOCX and privacy

- Word is the default converter. Close the original in Word first. If Word export fails, you can confirm a switch to LibreOffice for that file. Inspect fonts, revisions, comments and page breaks in the preview. Legacy DOC and DOCM are unsupported.
- Conversion runs locally. Word may request Automation access and permission for `~/Library/Caches/local.tankprint.desktop/Word`. Grant access only to that dedicated folder. Unexpected exits may leave temporary files.
- Version 0.7.1 stores both pass PDFs and a v2 manifest in a private task folder under `Pending` or `PendingQuick` in `~/Library/Application Support/local.tankprint.desktop/`. These files contain printable content. TankPrint verifies both PDFs and the sheet mapping, then checks the original queue and job IDs. The original documents are no longer needed after preparation.
- If preparation finished before the first submission attempt, choose **Send first pass**. If a reply was lost, refresh **Print Jobs** to look for the unique attempt ID. A missing number does not prove the job was never sent. Canceled or aborted passes keep their files and queue reservation for explicit recovery or removal. Resolve any conflicts before printing again. Legacy records cannot be resumed or converted. Local removal never cancels a CUPS job.
- While manual duplex is in progress, the other window can edit, export and use another queue. It must wait before submitting to the same queue. This protection covers only these two windows and cannot prevent jobs from other apps or other queues for the same device.
- Review first-pass order and second-pass rotation before printing. Expand **View actual print order** for copy, file, slot, padding and rotation details by pass. Changes to duplex settings or queue capabilities prompt a fresh review. Reading previews and exports omit print-only rotations.
- Printing sends the job to the selected system queue. IPP checks may require Local Network permission. Update checks contact GitHub only on request. They send no document contents, filenames or printer details. Downloads and installation are manual.
- Before [reporting a problem](https://github.com/meaqualice/TankPrint/issues/new/choose), remove filenames, user paths, queue names, addresses and serial numbers from screenshots and logs.

## Cancellation and timeouts

You can cancel imports, PDF export preparation, printer refreshes and queue queries. Canceling an import discards the batch. Canceling or timing out during export preparation leaves the destination intact. Some system calls and conversions may finish later in the background. The app ignores stale results. Manage submitted jobs separately in **Print Jobs**.

## Build and test

Each window has its own [document session](Sources/Shared/DocumentSession.swift), [printer session](Sources/Shared/QueueService.swift) and [job manager](Sources/Shared/PrintJobManager.swift). The [workspace](Sources/Shared/WorkspaceContext.swift) shares preferences and per-queue duplex settings, protects source files during export and coordinates queue reservations within the app. [Session tests](Tests/SessionBoundaries.swift) use injected services and isolated preferences. The platform-independent core lives in `Sources/Shared/`, macOS code in `Sources/macOS/`, and the iPadOS 17+ AirPrint target in `Sources/iPadOS/` (`TankPrintiPad.xcodeproj`).

On iPad, use the system AirPrint panel for single-pass jobs. The PDF includes every copy. Keep one copy and all pages selected, and check the printer and duplex settings. For manual reloads, submit directly. Each job saves its reversal setting. When recovering an older job, confirm the original setting once. If the receipt is missing, wait for output to stop, check that no jobs remain pending and count this batch before confirming or reporting an interruption.

Install Xcode and the macOS SDK. Tests also require Node.js 18+ to check the [offline player](Tools/DuplexSimulator/). Open <code>build/DuplexSimulator.html</code> after testing. The player is excluded from the app. The offline tests use Python 3 for synthetic DOCX fixtures and a temporary IPP receiver on 127.0.0.1. It receives synthetic PDFs through libcups without forwarding them or installing a queue. The window test requires a logged-in macOS desktop and uses simulated printers.

```sh
git clone https://github.com/meaqualice/TankPrint.git
cd TankPrint
./build.sh test
./Tests/window-smoke.sh
./Tests/ipad-build.sh
./build.sh
open build/TankPrint.app
```

The offline suite includes `./Tests/airprint-check.sh`. It runs the iPad model with a fake driver on macOS, checks the final PDF pixels and tests refusal, timeout, lost receipts and recovery after relaunch. With Xcode and the iOS SDK, `./Tests/ipad-build.sh` builds simulator and unsigned device targets without launching the app. CI runs both checks.

Run `./Tests/benchmark.sh` to benchmark [print preparation, previews and slow queues](docs/performance.md). After the offline tests, the following optional checks use installed converters, local queues or the public GitHub Releases API. They do not submit print jobs.

```sh
./Tests/word-smoke.sh
./build/word-check --libre
./build/printer-check --live
./build/sample --jobs
./build/sample --validate-ink -interfaceLanguage zh-Hans
./build/update-check --live
```

Use `./Tools/package.sh v0.7.2` for a local universal build. A matching version tag and release notes trigger the [release workflow](.github/workflows/release.yml). It runs the tests, verifies both packages and uploads a draft. Verify the downloaded assets with `./Tools/verify-release.sh path/to/downloads` before publishing.

[Changelog](CHANGELOG.md) · [Roadmap](TODO.md) · [Performance](docs/performance.md) · [Acknowledgements](README.md#参考项目) · [License (MITNC-1.0)](LICENSE)
