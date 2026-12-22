#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build/modules
dir=$(mktemp -d "$PWD/build/WindowTests.XXXXXX")
trap 'rm -rf "$dir"' EXIT
app="$dir/TankPrintWindowTest.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$dir/tmp"
cp -R Resources/*.lproj "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
plist="$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string TankPrintWindowTest "$plist"
plutil -replace CFBundleIdentifier -string local.tankprint.windowtests "$plist"
plutil -remove CFBundleDocumentTypes "$plist"
bin="$app/Contents/MacOS/TankPrintWindowTest"
xcrun swiftc -D TANKPRINT_WINDOW_TEST -parse-as-library -swift-version 5 \
  -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$PWD/build/modules" \
  -import-objc-header Sources/macOS/Printing.h Sources/Shared/*.swift Sources/macOS/*.swift Tests/WindowHarness.swift -lcups -o "$bin"
codesign --force --sign - "$app"
python3 - "$app" "$dir" <<'PY'
import pathlib, subprocess, sys
app, directory = sys.argv[1:]
output = pathlib.Path(directory) / 'output.log'
errors = pathlib.Path(directory) / 'errors.log'
subprocess.run(['open','-W','-n','--stdout',str(output),'--stderr',str(errors),
                '--env','CUPS_SERVER=127.0.0.1:1','--env',f'TMPDIR={directory}/tmp/',
                app,'--args','-interfaceLanguage','en','-ApplePersistenceIgnoreState','YES'],
               check=True, timeout=75)
text = output.read_text()
print(text, end='')
if 'PASS AppKit windows:' not in text:
    print(errors.read_text(), file=sys.stderr)
    sys.exit(1)
PY
