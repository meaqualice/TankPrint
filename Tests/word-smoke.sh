#!/bin/bash
# Optional real-Word smoke test. Never quit Word or dismiss a user's dialogs.
# Sourcing this file only defines functions; the offline harness supplies explicit
# fake executables instead of replacing osascript on PATH.
set -euo pipefail

smoke_bounded() {
  /usr/bin/perl -e 'my $seconds = shift; alarm $seconds; exec {$ARGV[0]} @ARGV or die $!' "$@"
}

smoke_directory() {
  [[ "$1" = /* && -d "$1" ]] || return 1
  (cd -P -- "$1" && /bin/pwd -P)
}

smoke_cleanup() {
  local status=$?
  trap - EXIT
  # Do not let a second interrupt prevent bounded cleanup of our own copy.
  trap '' HUP INT TERM
  if [[ -n "$smoke_job" ]]; then
    if [[ -f "$smoke_copy" && "$smoke_open_attempted" == 1 ]]; then
      # This script verifies the full path before closing a document; never
      # issue a close based on the basename or the currently active document.
      if ! smoke_bounded 4 "$smoke_osascript" "$smoke_script" --close-owned-copy "$smoke_copy" >/dev/null; then
        echo "Word could not close the owned smoke-test copy; check Word for a dialog." >&2
        [[ "$status" != 0 ]] || status=1
      fi
    fi
    if ! /bin/rm -rf -- "$smoke_job"; then
      [[ "$status" != 0 ]] || status=1
    fi
  fi
  exit "$status"
}

# Called only as an entry point in its own shell, not by a live interactive shell.
# The real converter already applies per-operation deadlines and UUID cleanup.
run_word_smoke() {
  local wordcheck="$1" fixture="$2" userhome="$3" hosttemp="$4"
  smoke_osascript="$5" smoke_script="$6"
  "$wordcheck" --real
  local reported root word_root shared_root stem
  reported=$(smoke_bounded 10 "$smoke_osascript" "$smoke_script" --temporary-items)
  root=$(smoke_directory "$reported") || {
    echo "Word did not provide an existing absolute temporary directory." >&2
    exit 1
  }
  word_root=$(smoke_directory "$userhome/Library/Containers/com.microsoft.Word/Data/tmp/TemporaryItems" || true)
  shared_root=$(smoke_directory "${hosttemp%/}/TemporaryItems" || true)
  if [[ "$root" != "$word_root" && "$root" != "$shared_root" ]]; then
    echo "Word returned a directory outside the standard Temporary Items locations." >&2
    exit 1
  fi
  stem="TP-$(/usr/bin/uuidgen)"
  smoke_job='' smoke_copy='' smoke_open_attempted=0
  trap smoke_cleanup EXIT
  # Do not exit between mkdir's success and recording our ownership. Defer a
  # signal during that short boundary, and never delete a failed mkdir target.
  smoke_signal=0
  trap 'smoke_signal=129' HUP
  trap 'smoke_signal=130' INT
  trap 'smoke_signal=143' TERM
  (trap '' HUP INT TERM; /bin/mkdir -m 700 -- "$root/$stem")
  smoke_job="$root/$stem"
  smoke_copy="$smoke_job/$stem.docx"
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  [[ "$smoke_signal" == 0 ]] || exit "$smoke_signal"
  /bin/cp -- "$fixture" "$smoke_copy"
  smoke_open_attempted=1
  smoke_bounded 10 "$smoke_osascript" - "$smoke_copy" <<'SCRIPT'
on run argv
    set f to POSIX file (item 1 of argv) as alias
    with timeout of 7 seconds
        tell application id "com.microsoft.Word" to open f read only true add to recent files false
    end timeout
end run
SCRIPT
  local result
  result=$(smoke_bounded 10 "$smoke_osascript" "$smoke_script" "$smoke_copy")
  echo "Expected busy, got $result"
  test "$result" = busy
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  cd "$(dirname "$0")/.."
  run_word_smoke "$PWD/build/word-check" "$PWD/build/word-test/中文排版.docx" "$HOME" "${TMPDIR:?Missing TMPDIR}" \
    /usr/bin/osascript "$PWD/Resources/Word.applescript"
fi
