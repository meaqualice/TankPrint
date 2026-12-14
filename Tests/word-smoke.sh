#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./build/word-check --real
work="$HOME/Library/Caches/local.tankprint.desktop/Word"
name="TP-$(uuidgen).docx"
trap 'rm -f "$work/$name"' EXIT
cp build/word-test/中文排版.docx "$work/$name"
osascript - "$work/$name" <<'SCRIPT'
on run argv
    set f to POSIX file (item 1 of argv) as alias
    tell application id "com.microsoft.Word" to open f read only true add to recent files false
end run
SCRIPT
result=$(osascript Resources/Word.applescript "$work/$name") || result=error
osascript - "$name" <<'SCRIPT'
on run argv
    set docName to item 1 of argv
    tell application id "com.microsoft.Word" to close document docName saving no
end run
SCRIPT
echo "Expected busy, got $result"
test "$result" = busy
