#!/bin/bash
# The earlier, already-delivered synthetic pair cannot be retrofitted with a visible nonce.
# Compare the actual user-facing sources to the sealed originals before touching the local PDFs.
set -euo pipefail
[[ $# -eq 2 || $# -eq 3 ]] || { echo 'Usage: word-unmarked-diagnostic.sh <sealed-kit> <folder-containing-original-DOCX-and-exported-PDFs> [word-check]' >&2; exit 2; }
kit=$1
out=$2
checker=${3:-"$(dirname "$0")/../build/word-check"}
for name in layout.docx review.docx; do
  cmp -s "$kit/$name" "$out/$name" || { echo "Source no longer matches the sealed fixture: $name" >&2; exit 1; }
done
exec "$checker" --fixture-dir "$kit" --unmarked-word-diagnostic "$out/layout.pdf" "$out/review.pdf"
