#!/bin/bash
# Cost recording and trimming checks. Run alone (bash tests/cases-cost.sh) or as part of run-tests.sh.
if ! declare -F check >/dev/null; then
  set -uo pipefail
  # shellcheck source=lib.sh
  source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
fi

echo "cost: collect usage from transcripts"
S=.harness/step.sh
# one request record: id model input cache_write cache_read output [ttl 5m|1h] [timestamp]
rec() { jq -cn --arg id "$1" --arg m "$2" --argjson i "$3" --argjson w "$4" --argjson r "$5" --argjson o "$6" --arg ttl "${7:-5m}" --arg ts "${8:-2026-11-30T10:00:00Z}" '
  {type:"assistant", timestamp:$ts, requestId:$id, message:{id:("m-"+$id), model:$m, content:[{type:"text",text:"secret words"}],
   usage:{input_tokens:$i, cache_creation_input_tokens:$w, cache_read_input_tokens:$r, output_tokens:$o,
          cache_creation:{ephemeral_5m_input_tokens:(if $ttl=="5m" then $w else 0 end), ephemeral_1h_input_tokens:(if $ttl=="1h" then $w else 0 end)}}}}'; }
fx_transcript() { # file model
  { rec r1 "$2" 2 1000 2000 10 5m 2026-11-30T10:00:00Z; rec r1 "$2" 2 1000 2000 50 5m 2026-11-30T10:00:01Z
    echo 'not json'
    rec s1 "<synthetic>" 999999 999999 999999 999999
    rec r2 "$2" 2 500 3000 100 1h 2026-11-30T10:00:09Z; } > "$1"
}
fx_queue() { # agent_id step transcript [run] [main_transcript]
  jq -cn --arg a "$1" --arg s "$2" --arg t "$3" --argjson run "${4:-1}" --arg main "${5:-}" \
    '{at:"2026-11-30T10:00:00Z", run:$run, session:1, step:$s, escalated:false, agent_id:$a, agent_type:("wreck-it-ralph:"+$s), transcript:$t, main_transcript:$main, session_uuid:"u1"}' >> .harness/usage-queue.jsonl
}
line() { jq -cs --arg a "$1" 'map(select(.agent_id == $a))' .harness/ledger.jsonl; }
usage_project() { new_project 1; echo '{"run": 1, "session": 1}' > .harness/.step_state.json; T="$P/t.jsonl"; fx_transcript "$T" "${1:-claude-opus-5-5}"; fx_queue a1 coder "$T"; }

usage_project
$S ledger collect >$LOGD/u1.log 2>&1
check "collect sums each request once"   'line a1 | jq -e "length==1 and (.[0] | .agent==\"coder\" and .source==\"transcript\" and .model==\"claude-opus-5-5\" and .input_tokens==4 and .output_tokens==150 and .cache_creation_tokens==1500 and .cache_creation_1h_tokens==500 and .cache_read_tokens==5000 and .requests==2 and .duration_ms==9000)" >/dev/null'
check "collect prices opus"              'line a1 | jq -e ".[0].cost_usd==0.013016 and .[0].cost_estimated==true" >/dev/null'
check "no conversation text is copied"   '[[ -s .harness/ledger.jsonl ]] && ! grep -q "secret words" .harness/ledger.jsonl'
$S ledger collect >/dev/null 2>&1
check "collect twice keeps one line"     'line a1 | jq -e "length==1" >/dev/null'
rec r3 claude-opus-5-5 0 0 0 100 >> "$T"; $S ledger collect >/dev/null 2>&1
check "a grown transcript replaces it"   'line a1 | jq -e "length==1 and .[0].output_tokens==250" >/dev/null'
check "totals count the collected line"  'out_has "^TOKENS=1754$" $S ledger total && out_has "^CACHE_READ=5000$" $S ledger total'
check "report says the cost is estimated" 'out_has "estimated from scripts/prices.json" $S ledger report'
set_cfg '.pricing["claude-opus-5-5"].output = 0'; $S ledger collect >/dev/null 2>&1
check "config.pricing overrides"         'line a1 | jq -e ".[0].cost_usd==0.010016" >/dev/null'

usage_project claude-opus-5-5
rec h1 "claude-haiku-5-5" 0 0 200000 1000000 > "$T"; $S ledger collect >/dev/null 2>&1
check "haiku uses the higher tier above 100k" 'line a1 | jq -e ".[0].cost_usd==2.51" >/dev/null'
usage_project "claude-opus-5-5[1m]"; $S ledger collect >/dev/null 2>&1
check "a context suffix is stripped from the model" 'line a1 | jq -e ".[0].model==\"claude-opus-5-5\" and .[0].cost_usd==0.013016" >/dev/null'
usage_project mystery-9; $S ledger collect >/dev/null 2>&1
check "unknown model has tokens but no cost" 'line a1 | jq -e ".[0].output_tokens==150 and (.[0] | has(\"cost_usd\") | not)" >/dev/null && out_has "no price for: mystery-9" $S ledger report'

usage_project; fx_queue gone tester "$P/not-there.jsonl"
check "collect survives a missing transcript" '$S ledger collect >$LOGD/u2.log 2>&1 && grep -q "not-there.jsonl" $LOGD/u2.log && grep -q "\"gone\"" .harness/usage-queue.jsonl && line gone | jq -e "length==0" >/dev/null && line a1 | jq -e "length==1" >/dev/null'
usage_project; echo 'broken queue line' >> .harness/usage-queue.jsonl
check "a broken queue line is ignored"        '$S ledger collect >/dev/null 2>&1 && line a1 | jq -e "length==1" >/dev/null'
fx_queue old planner "$T" 0; $S ledger collect >/dev/null 2>&1
check "entries of other runs leave the queue once recorded" '! grep -q "\"old\"" .harness/usage-queue.jsonl && grep -q "\"a1\"" .harness/usage-queue.jsonl && line old | jq -e "length==1" >/dev/null'
usage_project; D="$LOGD/dir with space"; mkdir -p "$D"; fx_transcript "$D/t.jsonl" claude-opus-5-5; fx_queue a2 tester "$D/t.jsonl"; $S ledger collect >/dev/null 2>&1
check "paths with spaces work"                'line a2 | jq -e ".[0].cost_usd==0.013016" >/dev/null'

usage_project
M="$P/main.jsonl"
{ rec old claude-sonnet-5-5 9 9 9 9 5m 1970-01-01T00:00:00Z; rec new claude-sonnet-5-5 10 0 1000 20; } > "$M"
rm .harness/usage-queue.jsonl; fx_queue a1 coder "$T" 1 "$M"
$S ledger collect >/dev/null 2>&1; $S ledger collect >/dev/null 2>&1
check "orchestrator is recorded once, from the run start on" 'line "main:u1:1" | jq -e "length==1 and .[0].agent==\"orchestrator\" and .[0].input_tokens==10" >/dev/null'
check "orchestrator is excluded from totals"  'out_has "^TOKENS=1654$" $S ledger total && out_has "^COST=0.013$" $S ledger total && out_has "^RUNS=1$" $S ledger total'
check "report shows the orchestrator and says it is not counted" 'out_has "orchestrator" $S ledger report && out_has "not counted" $S ledger report'
check "usage queue is git-ignored"            'grep -qxF usage-queue.jsonl .harness/.gitignore'

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  echo; echo "passed: $PASS  failed: $FAIL"
  [[ $FAIL -eq 0 ]]
fi
