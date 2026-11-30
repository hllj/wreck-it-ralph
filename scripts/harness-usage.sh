#!/bin/bash
# harness-usage.sh - turn queued agent transcripts into ledger lines (tokens and estimated cost).
#
# Usage: harness-usage.sh collect
#
# The SubagentStop hook only queues a pointer (.harness/usage-queue.jsonl): a transcript is written
# asynchronously, so it is read here, later. One ledger line per agent: collecting again replaces it. An
# entry of the current run stays queued and is read again, so a late write is picked up. The main session of
# the current run is recorded as "orchestrator" (informational: never counted against a budget).
# Only token numbers, model names and timestamps are read, never conversation text.
# Exit status is 0 unless the ledger itself cannot be written.

set -euo pipefail

PLUGIN_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HARNESS_DIR="${HARNESS_DIR:-.harness}"
CFG="$HARNESS_DIR/config.json"
STATE="$HARNESS_DIR/.step_state.json"
LEDGER="$HARNESS_DIR/ledger.jsonl"
QUEUE="$HARNESS_DIR/usage-queue.jsonl"
PRICES="$PLUGIN_ROOT/scripts/prices.json"

[[ "${1:-}" == collect ]] || { echo "usage: harness-usage.sh collect" >&2; exit 1; }
command -v jq >/dev/null || { echo "harness-usage: jq is required" >&2; exit 1; }

# A collect that was interrupted left its work file behind: put those entries back first.
WORK="$QUEUE.work"
[[ -f "$WORK" ]] && { cat "$WORK" >> "$QUEUE"; rm -f "$WORK"; }
[[ -s "$QUEUE" ]] || exit 0

prices="$(jq -c --slurpfile c <(cat "$CFG" 2>/dev/null || echo '{}') '.models * (($c[0] // {}).pricing // {})' "$PRICES" 2>/dev/null)" \
  || { echo "harness-usage: WARNING config.pricing is not usable; using the shipped prices" >&2; prices="$(jq -c .models "$PRICES")"; }
run="$(jq -r '.run // 0' "$STATE" 2>/dev/null || echo 0)"
ended="$(jq -r '.run_ended // false' "$STATE" 2>/dev/null || echo false)"

# transcript on stdin -> one object {model, tokens..., cost_usd?}, or nothing when it holds no request
PARSE='
  def n: . // 0;
  [inputs | fromjson? | select(type == "object" and .type == "assistant") | select((.message.usage | type) == "object")
    | select(.message.model != "<synthetic>") | select($since == "" or ((.timestamp // "") >= $since))]
  | group_by(.requestId // .message.id)
  | map(. as $g | {
      model: (($g[-1].message.model // "-") | sub("\\[.*$"; "")),
      ts: [$g[].timestamp | select(. != null) | sub("\\.[0-9]+"; "")],
      i: ([$g[].message.usage.input_tokens | n] | max),
      o: ([$g[].message.usage.output_tokens | n] | max),
      w: ([$g[].message.usage.cache_creation_input_tokens | n] | max),
      h: ([$g[].message.usage.cache_creation.ephemeral_1h_input_tokens | n] | max),
      r: ([$g[].message.usage.cache_read_input_tokens | n] | max) })
  | select(length > 0)
  | map(. + {cost: (. as $q | $prices[$q.model] as $p
      | if $p == null then null
        else (if $p.over != null and ($q.i + $q.w + $q.r) > $p.over.prompt_tokens then $p + $p.over else $p end) as $p
          | ($q.i * $p.input + $q.o * $p.output + $q.r * $p.cache_read
             + ($q.w - $q.h) * $p.cache_write_5m + $q.h * $p.cache_write_1h) / 1000000
        end)})
  | . as $q | ([$q[].ts[] | fromdateiso8601?] ) as $t
  | {model: ($q | group_by(.model) | max_by(length) | .[0].model),
     input_tokens: ([$q[].i] | add), output_tokens: ([$q[].o] | add),
     cache_creation_tokens: ([$q[].w] | add), cache_creation_1h_tokens: ([$q[].h] | add),
     cache_read_tokens: ([$q[].r] | add), requests: ($q | length),
     duration_ms: (if ($t | length) > 0 then (($t | max) - ($t | min)) * 1000 else 0 end)}
    + (if any($q[]; .cost == null) then {} else {cost_usd: (([$q[].cost] | add) * 1000000 | round / 1000000), cost_estimated: true} end)'

parse() { jq -Rn -c --argjson prices "$prices" --arg since "${2:-}" "$PARSE" "$1" 2>/dev/null; }

new="$(mktemp)"; keep="$(mktemp)"
trap 'rm -f "$new" "$keep"' EXIT
mv "$QUEUE" "$WORK"
mains=""
while IFS= read -r e; do
  [[ -n "$e" ]] || continue
  t="$(jq -r '.transcript // ""' <<<"$e")"; erun="$(jq -r '.run // 0' <<<"$e")"
  if [[ ! -r "$t" ]]; then
    echo "harness-usage: WARNING cannot read the transcript of agent $(jq -r .agent_id <<<"$e") yet: $t" >&2
    echo "$e" >> "$keep"; continue
  fi
  usage="$(parse "$t")" || usage=""
  if [[ -z "$usage" ]]; then echo "$e" >> "$keep"; continue; fi
  jq -c --argjson u "$usage" '{at, run, session, agent: .step, mode: "interactive", agent_id, source: "transcript"}
    + (if .escalated then {escalated: true} else {} end) + $u' <<<"$e" >> "$new"
  if [[ "$erun" == "$run" ]]; then
    echo "$e" >> "$keep"
    if [[ "$run" != 0 && "$ended" != true ]]; then
      mains+="$(jq -r 'select((.main_transcript // "") != "") | [.session_uuid // "-", .main_transcript] | @tsv' <<<"$e")"$'\n'
    fi
  fi
done < <(jq -Rc 'fromjson? | select(type == "object" and (.agent_id // "") != "")' "$WORK" | jq -sc 'group_by(.agent_id) | map(.[-1]) | sort_by(.at) | .[]')

if [[ -n "${mains//$'\n'/}" ]]; then
  since="$(jq -rn --argjson r "$run" '$r | todate | sub("Z$"; "")')"
  while IFS=$'\t' read -r uuid main; do
    [[ -n "$main" && -r "$main" ]] || continue
    usage="$(parse "$main" "$since")" || usage=""
    [[ -n "$usage" ]] || continue
    jq -cn --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson run "$run" --arg id "main:$uuid:$run" --argjson u "$usage" \
      '{at: $at, run: $run, session: 0, agent: "orchestrator", mode: "interactive", agent_id: $id, source: "transcript"} + $u' >> "$new"
  done < <(printf '%s' "$mains" | sort -u)
fi

if [[ -s "$new" ]]; then
  tmp="$LEDGER.tmp.$$"; : > "$tmp"
  if [[ -f "$LEDGER" ]]; then
    jq -Rc --slurpfile new "$new" 'fromjson? | select(.agent_id as $a | $a == null or all($new[]; .agent_id != $a))' "$LEDGER" > "$tmp"
  fi
  cat "$new" >> "$tmp"
  mv "$tmp" "$LEDGER"
fi
cat "$keep" >> "$QUEUE"
rm -f "$WORK"
