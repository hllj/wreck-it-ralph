#!/bin/bash
# harness-report.sh - the tester's verdict, backed by replay evidence. "No evidence, no PASS."
#
# Usage: report.sh <ID> pass|fail|blocked|inconclusive "<note>" [--findings <file.json>] [--criteria <file.json>] [--prior <file.json>]
#        report.sh check <ID> [--since ISO-TIME]
#
# pass          refused unless EVERY locked example of the feature has a passing replay result produced
#               for the current spec (example hash matches) during this tester run (.step_state tester_started_at).
#               On success: feature-list.sh pass.
# fail          verified and broken: feature-list.sh fail <note>.
# blocked       could not be tested (app/environment): the feature stays claimed, no failed attempt is counted.
# inconclusive  not enough evidence to decide: feature-list.sh ask <note> (a human decides).
# check         exit 0 if the evidence is complete (used by the gate at the end of a session).
#
# A feature that needs a sprint contract (contract.mode) is judged criterion by criterion: pass is refused
# unless the contract is approved and unchanged and EVERY criterion passed. `example` criteria are decided by
# the replay (the tester may only fail one); the rest come from --criteria: [{id, status: pass|fail|not_run,
# observed}]. No average: one failed criterion fails the feature.
#
# Every finding needs severity blocker|major|minor and "observed"; a fail needs a recorded defect (a failed
# example or criterion, or a finding). A fail keeps the open defects (open-findings.json). The next verdict
# is then a scoped re-check (see harness-recheck.sh): --prior [{id, status: fixed|still_broken|not_run,
# observed}] says what became of them; pass needs every one fixed; a new finding blocks only if it is a
# blocker or a major regression. Other new findings do not decide the verdict: they become one proposal.
#
# Writes .harness/evidence/<ID>/report.json and report.md (git-ignored; copy what you want to keep).

set -uo pipefail
HARNESS_DIR="${HARNESS_DIR:-.harness}"
HERE="$(cd "$(dirname "$0")" && pwd)"; FL="$HERE/feature-list.sh"
die() { echo "report: $*" >&2; exit 2; }
command -v jq >/dev/null || die "jq is required"
sha() { if command -v shasum >/dev/null 2>&1; then shasum -a 256; else sha256sum; fi | cut -d' ' -f1; }

MODE=report
if [[ "${1:-}" == check ]]; then MODE=check; shift; fi
ID="${1:-}"; [[ -n "$ID" ]] || die "usage: report.sh <ID> pass|fail|blocked|inconclusive \"<note>\"  |  report.sh check <ID> [--since T]"
shift
SINCE=""
if [[ "$MODE" == check ]]; then
  [[ "${1:-}" == "--since" ]] && SINCE="${2:-}"
else
  DECISION="${1:-}"; NOTE="${2:-}"; FINDINGS="[]"; CRITERIA="[]"; PRIOR=""
  shift; [[ $# -gt 0 ]] && shift
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --findings)
        ff="${2:-}"; [[ -f "$ff" ]] || die "--findings needs a JSON file (an array of {kind, criterion, input, expected, observed, severity})"
        jq -e 'type == "array" and all(.[]; type == "object")' "$ff" >/dev/null 2>&1 || die "$ff must be a JSON array of finding objects"
        jq -e 'all(.[]; (.severity | IN("blocker", "major", "minor")) and .observed != null
                 and (.observed | if type == "string" then test("[^[:space:]]") else true end))' "$ff" >/dev/null \
          || die "every finding needs \"severity\": blocker|major|minor and \"observed\": what you ran and saw"
        FINDINGS="$(jq -c . "$ff")" ;;
      --criteria)
        cf="${2:-}"; [[ -f "$cf" ]] || die "--criteria needs a JSON file (an array of {id, status: pass|fail|not_run, observed})"
        jq -e 'type == "array" and all(.[]; type == "object" and (.id | type == "string") and (.status | IN("pass", "fail", "not_run")))' "$cf" >/dev/null 2>&1 \
          || die "$cf must be a JSON array of {id, status: pass|fail|not_run, observed}"
        jq -e 'all(.[]; .status == "not_run" or (.observed | type == "string" and test("[^[:space:]]")))' "$cf" >/dev/null \
          || die "every pass or fail needs \"observed\": what you ran and saw"
        CRITERIA="$(jq -c . "$cf")" ;;
      --prior)
        pf="${2:-}"; [[ -f "$pf" ]] || die "--prior needs a JSON file (an array of {id, status: fixed|still_broken|not_run, observed})"
        jq -e 'type == "array" and all(.[]; type == "object" and (.id | type == "string") and (.status | IN("fixed", "still_broken", "not_run")))' "$pf" >/dev/null 2>&1 \
          || die "$pf must be a JSON array of {id, status: fixed|still_broken|not_run, observed}"
        jq -e 'all(.[]; .status == "not_run" or (.observed | type == "string" and test("[^[:space:]]")))' "$pf" >/dev/null \
          || die "every fixed or still_broken needs \"observed\": what you ran and saw"
        PRIOR="$(jq -c . "$pf")" ;;
      *) die "unknown option: $1" ;;
    esac
    shift; [[ $# -gt 0 ]] && shift
  done
  case "$DECISION" in pass|fail|blocked|inconclusive) ;; *) die "decision must be pass, fail, blocked or inconclusive" ;; esac
  [[ "$DECISION" == pass || -n "$NOTE" ]] || die "$DECISION needs a note (what you saw / what blocks you / the question)"
  st="$HARNESS_DIR/.step_state.json"
  [[ -f "$st" ]] && SINCE="$(jq -r '.tester_started_at // ""' "$st" 2>/dev/null)"
fi

DIR="$HARNESS_DIR/evidence/$ID"
examples="$("$FL" examples "$ID")" || exit 2

# one line per locked example: status of its replay evidence
results="[]"
while IFS=$'\t' read -r _ j; do
  [[ -z "$j" ]] && continue
  exid="$(jq -r .id <<<"$j")"; name="$(jq -r .name <<<"$j")"
  f="$DIR/$exid/result.json"; s="not_run"
  if [[ -f "$f" ]]; then
    want="$(jq -cS . <<<"$j" | sha)"
    if [[ "$(jq -r '.example_sha // ""' "$f")" != "$want" ]]; then s="altered"
    elif [[ -n "$SINCE" && "$(jq -r '.at // ""' "$f")" < "$SINCE" ]]; then s="stale"
    elif [[ "$(jq -r '.partial // false' "$f")" == true ]]; then s="partial"
    else s="$(jq -r '.status' "$f")"; fi
  fi
  results="$(jq -c --arg e "$exid" --arg n "$name" --arg s "$s" --arg p "$f" '. + [{example: $e, name: $n, status: $s, evidence: $p}]' <<<"$results")"
done <<<"$examples"
summary="$(jq -c '{total: length, passed: (map(select(.status == "pass")) | length),
                   failed: (map(select(.status == "fail" or .status == "error")) | length),
                   not_run: (map(select(.status != "pass" and .status != "fail" and .status != "error")) | length)}' <<<"$results")"
complete=0; jq -e '.passed == .total' <<<"$summary" >/dev/null && complete=1

# sprint contract: 0 = this feature needs one, 1 = it does not
needs=0; "$HERE/contract.sh" required "$ID" || needs=$?
[[ $needs -le 1 ]] || die "cannot tell whether $ID needs a sprint contract (see the message above)"
contract=null; chash=""; cwhy=""
if [[ $needs -eq 0 ]]; then
  if cwhy="$("$HERE/contract.sh" check "$ID" 2>&1)"; then cwhy=""; chash="$("$HERE/contract.sh" info "$ID" | jq -r .hash)"; fi
fi

if [[ "$MODE" == check ]]; then
  if [[ $complete -ne 1 ]]; then
    echo "report: $ID evidence incomplete: $(jq -r '[.[] | select(.status != "pass") | "\(.example)=\(.status)"] | join(", ")' <<<"$results")" >&2
    exit 1
  fi
  [[ $needs -eq 0 ]] || exit 0
  [[ -z "$cwhy" ]] || { echo "report: $ID has no approved contract to be judged against ($cwhy)" >&2; exit 1; }
  jq -e --arg h "$chash" --arg s "$SINCE" '.status == "passed" and .tested_at >= $s and .contract.sha256 == $h
      and .contract.total > 0 and .contract.passed == .contract.total' "$DIR/report.json" >/dev/null 2>&1 \
    || { echo "report: $ID evidence incomplete: no passing report of this run covers every criterion of the approved contract" >&2; exit 1; }
  exit 0
fi

if [[ $needs -eq 0 && -z "$cwhy" ]]; then
  cdoc="$("$HERE/contract.sh" show "$ID" | jq -c .contract)" || die "cannot read the contract of $ID"
  unknown="$(jq -r --argjson c "$cdoc" '[.[].id] - [$c.criteria[].id] | join(", ")' <<<"$CRITERIA")"
  [[ -z "$unknown" ]] || die "not in the contract of $ID: $unknown (the tester cannot add criteria; report new problems as findings)"
  contract="$(jq -cn --arg h "$chash" --argjson c "$cdoc" --argjson r "$results" --argjson t "$CRITERIA" '
    [$c.criteria[] | . as $x | ([$t[] | select(.id == $x.id)] | last) as $said
      | (if $x.kind == "example" then
           ([$r[] | select(.example == $x.ref) | .status][0] // "not_run") as $s
           | if $said.status == "fail" or $s == "fail" or $s == "error" then "fail" elif $s == "pass" then "pass" else "not_run" end
         else $said.status // "not_run" end) as $status
      | {id: $x.id, kind: $x.kind, text: $x.text, status: $status,
         observed: (if $x.kind == "example" and $said.status != "fail" then "replay of \($x.ref)" else $said.observed // "" end)}]
    | {sha256: $h, total: length, passed: (map(select(.status == "pass")) | length), failed: (map(select(.status == "fail")) | length),
       not_run: (map(select(.status == "not_run")) | length), criteria: .}')" || die "cannot judge the criteria of $ID"
fi

total="$(jq -r .total <<<"$summary")"
if [[ "$DECISION" == pass && "$total" -gt 0 && $complete -eq 0 ]]; then
  echo "report: NO EVIDENCE, NO PASS. Replay results for $ID are incomplete: $(jq -r '[.[] | select(.status != "pass") | "\(.example)=\(.status)"] | join(", ")' <<<"$results")" >&2
  echo "        run: .harness/replay.sh $ID   (statuses: not_run/stale = run it now; altered = example changed since the replay; partial = only some steps were replayed, run it without --step; fail/error = the feature is not passing)" >&2
  exit 1
fi

if [[ "$DECISION" == pass && $needs -eq 0 ]]; then
  [[ -z "$cwhy" ]] || { echo "report: $ID cannot pass without an approved sprint contract ($cwhy)" >&2; exit 1; }
  if ! jq -e '.passed == .total' <<<"$contract" >/dev/null; then
    echo "report: NO EVIDENCE, NO PASS. Contract criteria of $ID that did not pass: $(jq -r '[.criteria[] | select(.status != "pass") | "\(.id)=\(.status)"] | join(", ")' <<<"$contract")" >&2
    echo "        check each one and report it with --criteria <file.json>; a criterion that fails means the verdict is fail" >&2
    exit 1
  fi
fi

# scoped re-check: $scope holds the open defects this verdict is judged against; empty = a full check
scope="$("$HERE/harness-recheck.sh" scope "$ID")" || die "cannot tell whether $ID is on a re-check"
[[ -z "$PRIOR" || -n "$scope" ]] || die "$ID is not on a re-check: drop --prior (report problems with --findings)"
# judged: which new findings block, which are deferred, what became of the open defects, what stays open after a fail
judged="$(jq -cn --argjson f "$FINDINGS" --argjson prior "${PRIOR:-[]}" --argjson scope "${scope:-null}" '
  def blocking: .severity == "blocker" or (.kind == "regression" and .severity == "major");
  def pick: {kind, criterion, input, expected, observed, severity};
  (if $scope == null then [] else $scope.open end) as $open
  | (if $scope == null then 1 else $scope.next end) as $next
  | [$open[] | . as $d | ([$prior[] | select(.id == $d.id)] | last) as $said
      | {id: $d.id, status: ($said.status // "not_run"), observed: ($said.observed // ""), defect: $d}] as $was
  | (if $scope == null then $f else [$f[] | select(blocking)] end) as $new
  | ([$was[] | select(.status != "fixed") | .defect + (if .status == "still_broken" then {observed} else {} end)]) as $kept
  | {recheck: ($scope != null),
     unknown: ([$prior[].id] - [$open[].id]),
     prior: [$was[] | del(.defect)],
     unfixed: [$was[] | select(.status != "fixed") | "\(.id)=\(.status)"],
     still: [$was[] | select(.status == "still_broken") | .id],
     blocking: (if $scope == null then 0 else ($new | length) end),
     deferred: (if $scope == null then [] else [$f[] | select(blocking | not)] end),
     open: ($kept + ($new | to_entries | map({id: "D\($next + .key)"} + (.value | pick)))),
     next: ($next + ($new | length))}')" || die "cannot judge the findings of $ID"
unknown="$(jq -r '.unknown | join(", ")' <<<"$judged")"
[[ -z "$unknown" ]] || die "not an open defect of $ID: $unknown"

if [[ "$DECISION" == pass && -n "$scope" ]] && ! jq -e '(.unfixed | length) == 0 and .blocking == 0' <<<"$judged" >/dev/null; then
  echo "report: $ID is on a re-check and cannot pass. Open defects not fixed: $(jq -r '.unfixed | join(", ") | if . == "" then "none" else . end' <<<"$judged"); new blocking findings: $(jq -r .blocking <<<"$judged")" >&2
  echo "        report every open defect with --prior <file.json>; a defect that is still broken or a new blocker means the verdict is fail" >&2
  echo "        a defect you could not check (not_run) rules out pass: report blocked (cannot test) or inconclusive (cannot decide), never fixed" >&2
  exit 1
fi
if [[ "$DECISION" == fail ]] && ! jq -en --argjson s "$summary" --argjson c "$contract" --argjson f "$FINDINGS" --argjson j "$judged" \
     '$s.failed > 0 or ($c.failed // 0) > 0 or (if $j.recheck then ($j.still | length) > 0 or $j.blocking > 0 else ($f | length) > 0 end)' >/dev/null; then
  if [[ -n "$scope" ]]; then
    echo "report: $ID is on a re-check: it fails only for a failed example or criterion, an open defect reported still_broken (--prior), or a new blocker or major regression." >&2
    if jq -e 'any(.prior[]; .status == "not_run")' <<<"$judged" >/dev/null; then
      echo "        An open defect is not_run: report blocked (cannot test) or inconclusive (cannot decide). Never mark it fixed without seeing it." >&2
    else
      echo "        Nothing here blocks: report pass (with --prior) and put what you found in --findings; it becomes a proposal." >&2
    fi
  else
    echo "report: a fail needs a recorded defect: a failed example (replay.sh $ID), a failed contract criterion (--criteria), or at least one finding (--findings <file.json>)" >&2
  fi
  exit 1
fi

case "$DECISION" in pass) status=passed ;; fail) status=failed ;; *) status="$DECISION" ;; esac
mkdir -p "$DIR"
cov="null"
if [[ -f "$HARNESS_DIR/coverage/$ID.json" ]]; then
  cov="$(jq -c '{scope, note, since, tool, tool_version, commit_sha, tests_exit_code, changed_files: .summary, repository: .repository_summary}' "$HARNESS_DIR/coverage/$ID.json")"
  if [[ -f "$HARNESS_DIR/coverage/$ID-gaps.json" ]]; then
    cov="$(jq -c --slurpfile g "$HARNESS_DIR/coverage/$ID-gaps.json" '. + {gaps: ($g[0].gaps | {total: length, unclassified: (map(select(.classification == null)) | length),
         by_class: (map(select(.classification != null) | .classification) | group_by(.) | map({key: .[0], value: length}) | from_entries)})}' <<<"$cov")"
  fi
fi
if [[ "$cov" != null && -f "$HARNESS_DIR/coverage/$ID-ratchet.json" ]]; then
  cov="$(jq -c --slurpfile r "$HARNESS_DIR/coverage/$ID-ratchet.json" '. + {ratchet: ($r[0] | {verdict, mode, reason, regressions, baseline_commit})}' <<<"$cov")"
fi
jq -n --arg id "$ID" --arg s "$status" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg sha "$(git rev-parse HEAD 2>/dev/null || echo none)" \
      --arg note "$NOTE" --argjson findings "${FINDINGS:-[]}" --argjson sum "$summary" --argjson r "$results" --argjson cov "$cov" --argjson contract "$contract" --argjson j "$judged" \
  '(if $s == "passed" or $s == "failed" then $j.deferred else [] end) as $deferred
   | {recheck: $j.recheck, prior: $j.prior, deferred: $deferred, open: (if $s == "failed" then $j.open else [] end),
      contract: $contract, feature_id: $id, status: $s, tested_at: $at, commit_sha: $sha, examples: $sum, coverage: $cov, note: $note, findings: $findings, results: $r,
    replay: (["./.harness/replay.sh \($id)"] + ($r | map("./.harness/replay.sh \($id) --example \(.example)")))}' > "$DIR/report.json"
{
  echo "# $ID: $(printf %s "$status" | tr a-z A-Z)"
  echo
  echo "- Tested: $(jq -r .tested_at "$DIR/report.json") at commit $(jq -r .commit_sha "$DIR/report.json" | cut -c1-10)"
  echo "- Examples: $(jq -r '"\(.examples.passed)/\(.examples.total) passed, \(.examples.failed) failed, \(.examples.not_run) not run"' "$DIR/report.json")"
  [[ -n "$NOTE" ]] && echo "- Note: $NOTE"
  jq -r 'def line: "- [\(.severity // "?")/\(.kind // "?")] \(.criterion // "") input: \(.input | tojson) | expected: \(.expected | tojson) | observed: \(.observed | tojson)";
         def section($t): if length > 0 then "\n## \($t)\n" + (join("\n")) else empty end;
         (if (.prior | length) > 0 then [.prior[] | "- \(.id): **\(.status | ascii_upcase)** \(.observed)"] | section("Open defects re-checked") else empty end),
         (.deferred as $d | [(.findings - $d)[] | line] | section("Findings for the coder")),
         ([.deferred[] | line] | section("Deferred (proposed, not blocking)"))' "$DIR/report.json"
  echo
  jq -r 'if .coverage then "- Coverage (\(.coverage.scope), \(.coverage.note)): lines \(.coverage.changed_files.lines.covered)/\(.coverage.changed_files.lines.total)" + (if .coverage.changed_files.branches then ", branches \(.coverage.changed_files.branches.covered)/\(.coverage.changed_files.branches.total)" else ", branches n/a" end) + (if .coverage.gaps then "; gaps \(.coverage.gaps.total), unclassified \(.coverage.gaps.unclassified)" else "" end) + (if .coverage.ratchet then "; ratchet \(.coverage.ratchet.verdict) (\(.coverage.ratchet.mode))" else "" end) else empty end' "$DIR/report.json"
  echo
  jq -r 'if .contract then "## Contract criteria (\(.contract.passed)/\(.contract.total) passed, contract \(.contract.sha256[0:12]))\n" + ([.contract.criteria[] | "- \(.id) \(.text): **\(.status | ascii_upcase)** \(.observed)"] | join("\n")) + "\n" else empty end' "$DIR/report.json"
  echo "## Replay evidence"
  jq -r '.results[] | "- \(.example) \(.name): **\(.status | ascii_upcase)** (\(.evidence))"' "$DIR/report.json"
  echo
  echo "## Replay it yourself"
  echo '```bash'
  jq -r '.replay[]' "$DIR/report.json"
  echo '```'
} > "$DIR/report.md"

case "$DECISION" in
  pass)
    if "$FL" pass "$ID"; then
      rm -f "$DIR/open-findings.json" "$DIR/recheck-pass.json"
      run="$("$HERE/harness-recheck.sh" runkey)"
      if [[ -n "$scope" && -n "$run" ]]; then # a later report in this run is still a re-check
        jq -cn --arg spec "$("$FL" spec-hash "$ID")" --arg run "$run" --argjson base "$scope" '{spec: $spec, run: $run, base: $base}' > "$DIR/recheck-pass.json"
      fi
    else false; fi ;;
  fail)
    bad="$(jq -r '[.criteria[]? | select(.status == "fail") | .id] | join(", ")' <<<"$contract")"
    # the open defects: what a re-check has to see fixed. Their hash goes into the attempt history, so an edited file is ignored.
    jq -cn --arg spec "$("$FL" spec-hash "$ID")" --arg run "$("$HERE/harness-recheck.sh" runkey)" --argjson j "$judged" --argjson base "${scope:-null}" \
      '{spec: $spec, run: $run, next: $j.next, open: $j.open, base: $base}' > "$DIR/open-findings.json" \
      || die "cannot record the open defects of $ID"
    rm -f "$DIR/recheck-pass.json"
    "$FL" fail "$ID" "$NOTE${bad:+ (failed contract criteria: $bad)}" "$(sha < "$DIR/open-findings.json")" ;;
  blocked) "$FL" blocked "$ID" "$NOTE" ;;
  inconclusive) "$FL" ask "$ID" "$NOTE" ;;
esac
verdict_rc=$?

# findings a re-check does not block on are not lost: one proposal, for a human to approve
propose_deferred() {
  local payload pid out n
  payload="$(jq -c --arg id "$ID" 'def str: if . == null then "-" elif type == "string" then . else tojson end;
      {add: [.deferred[] | {description: ("Fix (found re-checking \($id)): \(.criterion // .kind // "finding" | str | .[0:60]): \(.observed | str | .[0:200])" | .[0:300]),
                            steps: ["Reproduce with input: \(.input | str | .[0:250])", "Expected: \(.expected | str | .[0:250])", "Observed: \(.observed | str | .[0:250])"]}]}' "$DIR/report.json")" || return 1
  pid="$(jq -r --argjson p "$payload" '[.proposals[] | select(.status == "pending" and .payload == $p) | .id][0] // ""' "$HARNESS_DIR/proposals.json" 2>/dev/null)" || pid=""
  n="$(jq '.add | length' <<<"$payload")"
  if [[ -z "$pid" ]]; then
    out="$("$HERE/backlog.sh" propose --by tester --reason "found while re-checking $ID: $n non-blocking finding(s)" <<<"$payload")" || return 1
    pid="$(sed -n 's/^proposed \([^ ]*\).*/\1/p' <<<"$out" | head -n1)"
  fi
  echo "report: deferred $n finding(s) -> ${pid:-a proposal}"
}
if [[ "$(jq -r '.deferred | length' "$DIR/report.json")" -gt 0 ]]; then
  propose_deferred || echo "report: WARNING could not file the deferred findings of $ID as a proposal; they are in $DIR/report.json ('deferred') - note them in progress.md" >&2
fi
echo "report: $ID $status (examples $(jq -r '"\(.passed)/\(.total)"' <<<"$summary")); see $DIR/report.md"
exit "$verdict_rc"
