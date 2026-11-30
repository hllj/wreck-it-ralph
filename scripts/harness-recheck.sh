#!/bin/bash
# harness-recheck.sh - is a feature on a scoped re-check? Asked by harness-report.sh and harness-step.sh.
#
# Usage: harness-recheck.sh scope <ID>   print {"open": [...], "next": N} when the next verdict of <ID> is a
#                                        scoped re-check, nothing when it is a full check
#        harness-recheck.sh runkey       "<run>:<session>:<tester start>" of this tester run, or nothing
#
# Scoped needs all of: tester.recheck is not "full"; evidence/<ID>/open-findings.json (written by report.sh on
# a fail) matches the feature spec and the hash stored in the attempt history; the feature failed since the
# last human answer or pass. Anything missing or changed means a full check.
set -uo pipefail
HARNESS_DIR="${HARNESS_DIR:-.harness}"
HERE="$(cd "$(dirname "$0")" && pwd)"; FL="$HERE/feature-list.sh"
# shellcheck source=harness-lib.sh
source "$HERE/harness-lib.sh"
die() { echo "recheck: $*" >&2; exit 2; }
command -v jq >/dev/null || die "jq is required"

runkey() {
  local st="$HARNESS_DIR/.step_state.json"
  [[ -f "$st" ]] || return 0
  jq -r 'select((.tester_started_at // "") != "") | "\(.run // 0):\(.session // 0):\(.tester_started_at)"' "$st" 2>/dev/null || true
}

scope() { # id
  local id="$1" f="$HARNESS_DIR/evidence/$1/open-findings.json" mode hash want fails key
  mode="$(jq -r '.tester.recheck // "scoped"' "$HARNESS_DIR/config.json" 2>/dev/null || echo scoped)"
  if [[ "$mode" != scoped ]]; then
    [[ "$mode" == full ]] || echo "recheck: WARNING tester.recheck must be \"scoped\" or \"full\", not \"$mode\"; using a full check" >&2
    return 0
  fi
  key="$(runkey)"
  # a re-check pass earlier in this tester run: a correcting report is judged against the same defects
  local passed="$HARNESS_DIR/evidence/$id/recheck-pass.json"
  if [[ -n "$key" ]] && jq -e --arg k "$key" '.run == $k' "$passed" >/dev/null 2>&1; then
    hash="$("$FL" spec-hash "$id")" || return 0
    jq -c --arg s "$hash" 'select(.spec == $s) | .base // empty' "$passed"
    return 0
  fi
  jq -e '(.open | type == "array") and (.next | type == "number")' "$f" >/dev/null 2>&1 || return 0
  hash="$("$FL" spec-hash "$id")" || return 0
  [[ "$(jq -r '.spec // ""' "$f")" == "$hash" ]] || return 0
  # only a defects hash recorded after the last human answer or pass counts
  want="$(jq -r --arg id "$id" '.features[] | select(.id == $id) | (.attempts // []) as $a
    | ([$a | to_entries[] | select(.value.event == "answer" or .value.event == "pass") | .key] | max // -1) as $last
    | [$a | to_entries[] | select(.key > $last) | .value.defects // empty] | last // ""' "$HARNESS_DIR/feature_list.json")"
  [[ -n "$want" && "$want" == "$(sha < "$f")" ]] || return 0
  fails="$("$FL" failures "$id")" || return 0
  [[ "$fails" -gt 0 ]] || return 0
  # a second report in the same tester run is judged against what the first one was judged against
  if [[ -n "$key" && "$(jq -r '.run // ""' "$f")" == "$key" ]]; then jq -c '.base // empty' "$f"; else jq -c '{open, next}' "$f"; fi
}

case "${1:-}" in
  scope) [[ -n "${2:-}" ]] || die "usage: scope <ID>"; scope "$2" ;;
  runkey) runkey ;;
  *) die "usage: harness-recheck.sh scope <ID> | runkey" ;;
esac
