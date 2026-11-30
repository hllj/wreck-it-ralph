#!/bin/bash
# contract.sh - sprint contracts: what "done" will be checked against, agreed before implementation.
#
# A contract ADDS to a feature's locked spec; it never changes it. Content and state are separate files:
#   .harness/contracts/<ID>.json                 written by the proposer: scope, criteria, assumptions
#   .harness/contracts/<ID>.state.json           written only by this script: state, round, hashes
#   .harness/contracts/<ID>.review-<round>.json  verdict and findings of each review
# Approval records a hash of the content and of the feature spec. `check` refuses a contract that changed
# afterwards or whose feature spec changed. NOTE: agents can write under .harness/, so these hashes catch
# accidents and drift, not a deliberate forgery of the state file.
#
# Usage: contract.sh <command> [args]
#   required <ID>                  exit 0 if the feature needs a contract (config contract.mode), 1 if not, 2 on error
#   lint <ID> [--file PATH]        machine checks of a contract (default: the stored one)
#   propose <ID> --file PATH       lint, then store it as `proposed` (a new round after a review)
#   review <ID> approved|needs_revision|needs_human [--file FINDINGS.json]
#                                  findings: [{"criterion": "C002", "issue": "...", "severity": "blocking|advisory"}]
#                                  no severity = blocking. needs_revision/needs_human need a blocking finding;
#                                  approved may carry advisory ones only
#   notes <ID>                     advisory findings of the current review, one line ("" when none)
#   check <ID>                     exit 0 only if approved, unchanged and not stale
#   status [ID]                    "<ID> <state> <round>" (tab separated)
#   show <ID>                      state and content
#   info <ID>                      JSON: state, round, stale, intact, content hash, escalated, repeated finding
#   void <ID> <why>                put a contract back to `proposed` (used by the gate)
#   escalate <ID>                  ask the human about a contract the reviews could not settle (used by the gate)

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HARNESS_DIR="${HARNESS_DIR:-.harness}"
export HARNESS_DIR
FILE="$HARNESS_DIR/feature_list.json"
CFG="$HARNESS_DIR/config.json"
DIR="$HARNESS_DIR/contracts"
FL="$PLUGIN_ROOT/scripts/feature-list.sh"
# shellcheck source=harness-lib.sh
source "$PLUGIN_ROOT/scripts/harness-lib.sh"

die() { echo "contract: $*" >&2; exit "${DIE_CODE:-1}"; }
command -v jq >/dev/null || die "jq is required"

need_id() { # id (also guards the id used in file names)
  [[ "${1:-}" =~ ^[A-Za-z0-9_-]+$ ]] || die "missing or invalid feature id"
  [[ -f "$FILE" ]] || die "$FILE not found"
  jq -e --arg id "$1" '.features[] | select(.id == $id)' "$FILE" >/dev/null || die "unknown feature id: $1"
}
content() { echo "$DIR/$1.json"; }
statef() { echo "$DIR/$1.state.json"; }
st() { local f; f="$(statef "$1")"; if [[ -f "$f" ]]; then jq -r --arg k "$2" '.[$k] // ""' "$f"; fi; }
content_hash() { jq -S . "$1" | sha; }
# only what a contract is judged against: reprioritizing or retagging a feature does not make it stale
spec_hash() { jq -S --arg id "$1" '.features[] | select(.id == $id) | {description, steps, verify, examples}' "$FILE" | sha; }
write_state() { # id state round [approved content hash]
  local tmp; mkdir -p "$DIR"; tmp="$(statef "$1").tmp.$$"
  jq -n --arg s "$2" --argjson r "$3" --arg spec "$(spec_hash "$1")" --arg a "${4:-}" --arg t "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '{state: $s, round: $r, spec_sha256: $spec, updated_at: $t} + (if $a != "" then {approved_sha256: $a} else {} end)' > "$tmp"
  mv "$tmp" "$(statef "$1")"
}

# One line per problem; no output means the contract passes the machine checks.
LINT='
def str: type == "string" and (gsub("\\s"; "") | length > 0);
def strs: type == "array" and all(.[]; str);
$feature[0] as $f
| ($f.steps | length) as $n
| (($f.examples // []) | map(.id)) as $locked
| (($f.verify // []) | if type == "string" then 1 else length end) as $nv
| if type != "object" then "the contract must be a JSON object" else
  (if .feature != $f.id then "\"feature\" must be \($f.id)" else empty end),
  (["state", "round", "approved_sha256", "spec_sha256"][] as $k | if has($k) then "\"\($k)\" is written by the harness, remove it" else empty end),
  (if ((.scope.in? // null) | (strs and length > 0)) then empty else "scope.in must be a non-empty list of strings" end),
  (if ((.scope.out? // []) | strs) then empty else "scope.out must be a list of strings" end),
  (if (.verification | str) then empty else "\"verification\" must say how the result will be checked" end),
  (if ((.assumptions // []) | strs) then empty else "assumptions must be a list of strings" end),
  (if ((.open_questions // []) | strs) then empty else "open_questions must be a list of strings" end),
  (if (.criteria | type == "array" and length > 0 and all(.[]; type == "object")) then
    (if ([.criteria[].id] | length != (unique | length)) then "criterion ids must be unique" else empty end),
    (.criteria[]
      | . as $c | (.id | tostring) as $id
      | (if (.id | type == "string" and test("^C[0-9]+$")) then empty else "criterion \($id): id must be C<number>" end),
        (if (.text | str) then empty else "criterion \($id): text is required" end),
        (if ([.text, .observe] | map(select(type == "string")) | any(test("(works?|behaves?) (correctly|properly|fine|as expected)|should work"; "i")))
         then "criterion \($id): say what is observed, not that it works" else empty end),
        (if ((.covers // []) | type == "array" and all(.[]; type == "number" and . == floor and . >= 1 and . <= $n))
         then empty else "criterion \($id): covers must list step numbers 1-\($n)" end),
        (if .kind == "example" then
           (if (.ref as $r | $locked | index([$r])) != null then empty else "criterion \($id): ref must name a locked example" end)
         elif .kind == "proposed_example" then
           (if (.example | type == "object") then empty else "criterion \($id): example object is required" end)
         elif .kind == "verify" then
           (if (.command_ref | type == "string" and test("^verify\\[[0-9]+\\]$") and (ltrimstr("verify[") | rtrimstr("]") | tonumber) < $nv)
            then empty else "criterion \($id): command_ref must be verify[0..] of an existing verify command" end)
         elif .kind == "probe" then
           (if (.observe | str) then empty else "criterion \($id): observe must state the observable condition" end)
         else "criterion \($id): kind must be example, proposed_example, verify or probe" end)),
    (([.criteria[] | (.covers // []) | if type == "array" then .[] else empty end] | unique) as $covered
      | range(1; $n + 1) as $i | if ($covered | index([$i])) == null then "step \($i) is covered by no criterion: \($f.steps[$i - 1])" else empty end),
    (([.criteria[] | select(.kind == "example") | .ref]) as $refs
      | $locked[] as $e | if ($refs | index([$e])) == null then "locked example \($e) is not referenced (a contract may add checks, never drop one)" else empty end)
   else "criteria must be a non-empty list of objects" end)
  end'

lint() { # id file -> 0 ok; prints problems and returns 1
  local id="$1" f="$2" problems tmp ft
  [[ -f "$f" ]] || die "$f not found"
  jq -e . "$f" >/dev/null 2>&1 || die "$f is not valid JSON"
  ft="$(mktemp)"; jq --arg id "$id" '.features[] | select(.id == $id)' "$FILE" > "$ft"
  problems="$(jq -r --slurpfile feature "$ft" "$LINT" "$f")" || { rm -f "$ft"; die "could not lint $f"; }
  rm -f "$ft"
  if [[ -z "$problems" ]]; then
    # proposed examples follow the same schema as locked ones: validate them with the same code
    tmp="$(mktemp)"
    jq --arg id "$id" --slurpfile c "$f" '
      {features: [.features[] | select(.id == $id) | .depends_on = []
        | .examples = ((.examples // []) + [$c[0].criteria | to_entries[] | select(.value.kind == "proposed_example")
            | .value.example + {id: "EX\(900000 + .key)", name: .value.text}])]}' "$FILE" > "$tmp"
    "$FL" validate --file "$tmp" >/dev/null 2>&1 \
      || problems='a proposed example is not a valid example. Shape: {"input": {...}, "expect": {non-empty}, "assertions": {"<expect key>": "exact|partial|contains|regex"}} (assertions optional), or {"steps": [<those>, ...]}'
    rm -f "$tmp"
  fi
  [[ -z "$problems" ]] && return 0
  sed 's/^/contract: /' <<<"$problems" >&2
  return 1
}

BLOCKING='[.[] | select((.severity // "blocking") == "blocking")]'   # a finding without severity blocks

check() { # id
  local id="$1" state
  state="$(st "$id" state)"
  [[ "$state" == approved ]] || { echo "contract: $id has no approved contract (state: ${state:-none})" >&2; return 1; }
  [[ -f "$(content "$id")" && "$(content_hash "$(content "$id")" 2>/dev/null)" == "$(st "$id" approved_sha256)" ]] \
    || { echo "contract: the contract of $id changed after approval" >&2; return 1; }
  [[ "$(spec_hash "$id")" == "$(st "$id" spec_sha256)" ]] \
    || { echo "contract: the contract of $id is stale: the feature spec changed since it was agreed; propose it again" >&2; return 1; }
}

status_line() { local s r; s="$(st "$1" state)"; r="$(st "$1" round)"; printf '%s\t%s\t%s\n' "$1" "${s:-none}" "${r:-0}"; }

cmd="${1:-}"; shift || true
case "$cmd" in
  required)
    DIE_CODE=2; need_id "${1:-}"
    mode="off"
    if [[ -f "$CFG" ]]; then mode="$(jq -r '.contract.mode // "off"' "$CFG" 2>/dev/null)" || die "$CFG is not valid JSON"; fi
    case "$mode" in
      off) exit 1 ;;
      all) exit 0 ;;
      auto)
        min="$(jq -r '.contract.min_steps // 3' "$CFG")"; [[ "$min" =~ ^[0-9]+$ ]] || die "contract.min_steps must be a number"
        jq -e --arg id "$1" --argjson min "$min" '.features[] | select(.id == $id) | .contract == true or ((.steps | length) >= $min)' "$FILE" >/dev/null && exit 0
        exit 1 ;;
      *) die "contract.mode must be off, auto or all, not '$mode'" ;;
    esac
    ;;
  lint)
    need_id "${1:-}"; id="$1"; f="$(content "$id")"
    [[ "${2:-}" == "--file" ]] && f="${3:?path required}"
    lint "$id" "$f" || exit 1
    echo "ok: contract of $id"
    ;;
  propose)
    need_id "${1:-}"; id="$1"
    [[ "${2:-}" == "--file" ]] || die "usage: propose <ID> --file PATH"
    f="${3:?path required}"
    jq -e --arg id "$id" '.features[] | select(.id == $id) | .dropped != true and ((.status // "todo") | IN("todo", "failing"))' "$FILE" >/dev/null \
      || die "$id is not open for a contract (only todo or failing features)"
    state="$(st "$id" state)"; round="$(st "$id" round)"; round="${round:-0}"
    stale=0; [[ -n "$state" && "$(spec_hash "$id")" != "$(st "$id" spec_sha256)" ]] && stale=1
    [[ "$state" == approved && $stale -eq 0 ]] && die "$id already has an approved contract; it is locked"
    lint "$id" "$f" || die "not proposed: fix the problems above"
    escalated="$(st "$id" escalated)"   # a human answered: a new cycle of rounds starts
    if [[ -z "$state" || $stale -eq 1 || "$escalated" == true ]]; then round=1
    elif [[ "$state" != proposed ]]; then round=$((round + 1)); fi
    mkdir -p "$DIR"; tmp="$(content "$id").tmp.$$"; jq . "$f" > "$tmp" && mv "$tmp" "$(content "$id")"
    write_state "$id" proposed "$round"
    echo "proposed contract of $id (round $round)"
    ;;
  review)
    need_id "${1:-}"; id="$1"; verdict="${2:-}"; findings='[]'
    case "$verdict" in approved|needs_revision|needs_human) ;; *) die "verdict must be approved, needs_revision or needs_human" ;; esac
    if [[ "${3:-}" == "--file" ]]; then
      findings="$(jq -c . "${4:?path required}" 2>/dev/null)" || die "findings are not valid JSON"
      jq -e 'type == "array" and all(.[]; type == "object" and (.issue | type == "string" and length > 0))' <<<"$findings" >/dev/null \
        || die "findings must be a list of {criterion?, issue, severity?}"
      jq -e 'all(.[]; (.severity // "blocking") | IN("blocking", "advisory"))' <<<"$findings" >/dev/null \
        || die "a finding's severity must be blocking or advisory"
    fi
    blocking="$(jq "$BLOCKING | length" <<<"$findings")"
    if [[ "$verdict" == approved ]]; then
      [[ "$blocking" == 0 ]] || die "an approval cannot carry blocking findings: mark them \"severity\": \"advisory\" only if they are, otherwise answer needs_revision"
    else
      [[ "$findings" != '[]' ]] || die "$verdict needs findings (--file) that say what is wrong"
      [[ "$blocking" != 0 ]] || die "$verdict needs a blocking finding; if everything left is advisory, approve and pass the findings with --file"
    fi
    [[ "$(st "$id" state)" == proposed ]] || die "$id has no proposed contract to review"
    [[ "$(spec_hash "$id")" == "$(st "$id" spec_sha256)" ]] || die "the feature spec changed since this contract was proposed; propose it again"
    round="$(st "$id" round)"; hash=""
    if [[ "$verdict" == approved ]]; then
      lint "$id" "$(content "$id")" || die "cannot approve a contract that fails the machine checks"
      hash="$(content_hash "$(content "$id")")"
    fi
    jq -n --arg v "$verdict" --argjson f "$findings" --argjson r "$round" '{verdict: $v, round: $r, findings: $f}' > "$DIR/$id.review-$round.json"
    write_state "$id" "$verdict" "$round" "$hash"
    echo "$id: $verdict (round $round)"
    ;;
  check)
    need_id "${1:-}"; check "$1" || exit 1
    echo "ok: $1 has an approved contract"
    ;;
  status)
    if [[ -n "${1:-}" ]]; then need_id "$1"; status_line "$1"
    else for s in "$DIR"/*.state.json; do [[ -f "$s" ]] || continue; id="$(basename "$s" .state.json)"; status_line "$id"; done; fi
    ;;
  show)
    need_id "${1:-}"
    [[ -f "$(content "$1")" ]] || die "$1 has no contract"
    jq -n --slurpfile s "$(statef "$1")" --slurpfile c "$(content "$1")" '{state: $s[0], contract: $c[0]}'
    ;;
  info)
    need_id "${1:-}"; id="$1"; state="$(st "$id" state)"; round="$(st "$id" round)"; round="${round:-0}"
    stale=false; intact=false; hash=""; repeated=false
    [[ -f "$(content "$id")" ]] && hash="$(content_hash "$(content "$id")" 2>/dev/null || echo unreadable)"
    [[ -n "$state" && "$(spec_hash "$id")" != "$(st "$id" spec_sha256)" ]] && stale=true
    [[ "$state" == approved && "$hash" == "$(st "$id" approved_sha256)" ]] && intact=true
    a="$DIR/$id.review-$((round - 1)).json"; b="$DIR/$id.review-$round.json"
    if [[ $round -ge 2 && -f "$a" && -f "$b" ]]; then
      repeated="$(jq -n --slurpfile a "$a" --slurpfile b "$b" '
        def keys_of: [.findings[] | select((.severity // "blocking") == "blocking") | "\(.criterion // "")|\(.issue | ascii_downcase | gsub("[^a-z0-9]+"; " "))"];
        ($a[0] | keys_of) as $x | ($b[0] | keys_of) | any(. as $k | $x | index([$k]) != null)')"
    fi
    jq -cn --arg s "$state" --argjson r "$round" --argjson st "$stale" --argjson in "$intact" --arg h "$hash" --argjson rep "$repeated" \
      --argjson esc "$([[ "$(st "$id" escalated)" == true ]] && echo true || echo false)" \
      '{state: $s, round: $r, stale: $st, intact: $in, hash: $h, repeated: $rep, escalated: $esc}'
    ;;
  notes)
    need_id "${1:-}"; f="$DIR/$1.review-$(st "$1" round).json"
    [[ -f "$f" ]] || exit 0
    jq -r '[.findings[] | select(.severity == "advisory") | "[\(.criterion // "-")] \(.issue | .[0:200])"] | .[0:8] | join("; ")' "$f"
    ;;
  void)
    need_id "${1:-}"; id="$1"
    [[ -n "$(st "$id" state)" && -f "$(content "$id")" ]] || die "$id has no contract"
    round="$(st "$id" round)"; write_state "$id" proposed "${round:-1}"
    echo "contract: $id is back to proposed: ${2:-voided}" >&2
    ;;
  escalate)
    need_id "${1:-}"; id="$1"; state="$(st "$id" state)"; round="$(st "$id" round)"
    case "$state" in needs_revision|needs_human) ;; *) die "$id has nothing to escalate (state: ${state:-none})" ;; esac
    issues="$(jq -r '[.findings[] | select((.severity // "blocking") == "blocking") | .issue] | join("; ") | .[0:400]' "$DIR/$id.review-$round.json" 2>/dev/null || true)"
    "$FL" ask "$id" "stage: contract (round $round, $state): ${issues:-no findings recorded}. How should this be decided?" >/dev/null
    tmp="$(statef "$id").tmp.$$"; jq '.escalated = true' "$(statef "$id")" > "$tmp" && mv "$tmp" "$(statef "$id")"
    echo "contract: $id escalated to a human"
    ;;
  *)
    sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//' >&2
    exit 1
    ;;
esac
