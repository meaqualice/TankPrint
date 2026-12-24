#!/bin/bash
# Explicit opt-in: launches a synthetic isolated application window and the installed Word.
# All app queue transport functions reject jobs; the default build.sh test remains offline.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" != 2 || "$1" != --real-word ]]; then
  echo "Usage: $0 --real-word SYNTHETIC_FIXTURE_DIRECTORY" >&2
  echo 'Use the generated build/word-test directory (Tests/fixture.py). Never pass user documents.' >&2
  exit 64
fi
source_dir=$(cd "$2" && pwd -P)
mkdir -p build/modules
root=$(mktemp -d "$PWD/build/WordAppSmoke.XXXXXX")
trap 'rm -rf "$root"' EXIT
app="$root/TankPrintWordImportTest.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$root/tmp" "$root/fixtures"
# Reject all other DOCX input paths. Only the fixture directory is copied to the bundle's work.
for f in modern-plain.docx layout.docx review.docx fixture-id.txt; do
  cp "$source_dir/$f" "$root/fixtures/$f"
done
# A valid cohort file alone is not enough to identify a synthetic input. Fail
# before launching Word unless each of the exact fixture members is role-marked.
python3 - "$root/fixtures" <<'PYFIX'
import pathlib, re, sys, zipfile
folder = pathlib.Path(sys.argv[1])
cohort = (folder / 'fixture-id.txt').read_text(encoding='ascii').strip()
if not re.fullmatch('[0-9A-F]{16}', cohort):
    raise SystemExit('Invalid synthetic fixture cohort')
for file, marker in [('modern-plain.docx', 'PLAIN'), ('layout.docx', 'LAY'), ('review.docx', 'REV')]:
    with zipfile.ZipFile(folder / file) as z:
        xml = z.read('word/document.xml')
        if (marker + cohort).encode('ascii') not in xml or b'compatibilityMode' not in z.read('word/settings.xml'):
            raise SystemExit('Fixture role/cohort mismatch: ' + file)
PYFIX
cp -R Resources/*.lproj "$app/Contents/Resources/"
cp Resources/Word.applescript "$app/Contents/Resources/"
cp Info.plist "$app/Contents/"
plist="$app/Contents/Info.plist"
plutil -replace CFBundleExecutable -string TankPrintWordImportTest "$plist"
plutil -replace CFBundleIdentifier -string local.tankprint.wordimporttests "$plist"
plutil -remove CFBundleDocumentTypes "$plist"
bin="$app/Contents/MacOS/TankPrintWordImportTest"
xcrun swiftc -D TANKPRINT_WORD_IMPORT_TEST -parse-as-library -swift-version 5 \
  -target "$(uname -m)-apple-macosx14.0" -module-cache-path "$PWD/build/modules" \
  -import-objc-header Sources/macOS/Printing.h Sources/Shared/*.swift Sources/macOS/*.swift \
  Tests/WordImportHarness.swift -lcups -o "$bin"
codesign --force --sign - "$app"
# Run the exact test binary as the child so only its own PID can be terminated.
# The Word subprocess/ownership cleanup remains the actual application's responsibility.
python3 - "$bin" "$root" <<'PY'
import os, pathlib, subprocess, sys
binary, root = sys.argv[1:]
env = dict(os.environ, CUPS_SERVER='127.0.0.1:1', TMPDIR=root+'/tmp/',
           TANKPRINT_WORD_SMOKE_FIXTURES=root+'/fixtures')
proc = subprocess.Popen([binary, '-interfaceLanguage', 'en', '-ApplePersistenceIgnoreState', 'YES'],
                        env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
try:
    out, err = proc.communicate(timeout=70)
except subprocess.TimeoutExpired:
    # Only this dedicated test app: never terminate Word or acknowledge modal dialogs.
    proc.terminate()
    try: out, err = proc.communicate(timeout=5)
    except subprocess.TimeoutExpired:
        proc.kill()
        out, err = proc.communicate()
    print(out, end=''); print(err, file=sys.stderr, end='')
    raise SystemExit('FAIL Word app timed out; inspect for Word permission/dialog without accepting it')
print(out, end='')
if proc.returncode or 'PASS real Word AppKit/SwiftUI import:' not in out:
    print(err, file=sys.stderr, end='')
    raise SystemExit(1)
PY
