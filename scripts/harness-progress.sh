#!/bin/bash
# harness-progress.sh [<feature id>] - the part of .harness/progress.md an agent needs, at most 8192 bytes.
#
# Entries are the blocks starting with "## ". Prints, in file order, the 3 newest, plus up to 2 newest
# earlier ones that mention the feature. A log without entries is printed from the start. When something has
# to be cut, long entries are shortened first (short ones stay whole) and the last line says so.

set -euo pipefail

HARNESS_DIR="${HARNESS_DIR:-.harness}"
F="$HARNESS_DIR/progress.md"
[[ -f "$F" ]] || { echo "no progress log yet ($F)"; exit 0; }

LC_ALL=C awk -v id="${1:-}" -v cap=8192 -v path="$F" '
  /^## / { n++ }
  n { block[n] = block[n] $0 "\n"; next }
  { head = head $0 "\n" }
  # keep whole lines while they fit; a last partial line never ends inside a multi-byte character
  function clip(s, max,    out, line, parts, i, k) {
    if (length(s) <= max) return s
    k = split(s, parts, "\n"); out = ""
    for (i = 1; i <= k; i++) {
      line = parts[i] "\n"
      if (length(out) + length(line) <= max) { out = out line; continue }
      line = substr(parts[i], 1, max - length(out) - 1); sub(/[\200-\377]+$/, "", line)
      if (max - length(out) > 1) out = out line "\n"
      break
    }
    return out
  }
  END {
    note = "[cut: full log in " path "]\n"
    if (!n) {
      if (length(head) <= cap) printf "%s", head
      else printf "%s%s", clip(head, cap - length(note)), note
      exit
    }
    for (i = n; i > 0 && i > n - 3; i--) want[i] = 1
    if (id != "") {
      re = "(^|[^A-Za-z0-9_])" id "([^A-Za-z0-9_]|$)"
      for (i = n - 3; i > 0 && found < 2; i--) if (block[i] ~ re) { want[i] = 1; found++ }
    }
    total = 0; left = 0
    for (i = 1; i <= n; i++) if (i in want) { total += length(block[i]); left++ }
    if (total <= cap) { for (i = 1; i <= n; i++) if (i in want) printf "%s", block[i]; exit }
    room = cap - length(note)
    do {
      moved = 0; share = int(room / left)
      for (i = 1; i <= n; i++) if ((i in want) && !(i in max) && length(block[i]) <= share) { max[i] = length(block[i]); room -= max[i]; left--; moved = 1 }
    } while (moved && left > 0)
    if (left > 0) share = int(room / left)
    for (i = 1; i <= n; i++) if (i in want) printf "%s", clip(block[i], (i in max) ? max[i] : share)
    printf "%s", note
  }' "$F"
