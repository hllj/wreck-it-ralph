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

echo "cost: SubagentStop hook"
HOOKU="$ROOT/hooks/usage-hook.sh"
hk() { # agent_type transcript [agent_id] [cwd]
  jq -cn --arg c "${4:-$PWD}" --arg t "$1" --arg p "$2" --arg a "${3:-a9}" \
    '{cwd:$c, session_id:"u1", agent_id:$a, agent_type:$t, agent_transcript_path:$p, transcript_path:$p, hook_event_name:"SubagentStop"}' | bash "$HOOKU"
}
q() { jq -cs --arg a "$1" 'map(select(.agent_id == $a))' .harness/usage-queue.jsonl 2>/dev/null || echo '[]'; }
new_project 1; T="$LOGD/hook.jsonl"; fx_transcript "$T" claude-opus-5-5 # outside the project: begin refuses a dirty tree
hk wreck-it-ralph:planner "$T" p1
check "hook queues a harness agent outside a session" 'q p1 | jq -e --arg t "$T" ".[0] | .run==0 and .session==0 and .step==\"planner\" and .transcript==\$t and .session_uuid==\"u1\"" >/dev/null'
hk general-purpose "$T" g0
check "hook ignores other agents outside a session"   'q g0 | jq -e "length==0" >/dev/null'
$S begin --new-run >/dev/null 2>&1; $S task coder >/dev/null
hk wreck-it-ralph:coder "$T" c1
check "hook uses the step of the open session"        'q c1 | jq -e ".[0] | .step==\"coder\" and .session==1 and .run>0 and .escalated==false" >/dev/null'
hk general-purpose "$T" g1
check "another agent during a built-in step is ignored" 'q g1 | jq -e "length==0" >/dev/null'
hk wreck-it-ralph:planner "$T" p2
check "a planner beside the loop is not charged to it" 'q p2 | jq -e ".[0].run==0 and .[0].step==\"planner\"" >/dev/null'
mkdir -p sub; hk wreck-it-ralph:coder "$T" c2 "$P/sub"
check "hook finds the project from a subdirectory"    'q c2 | jq -e "length==1" >/dev/null'
HARNESS_HEADLESS=1 hk wreck-it-ralph:coder "$T" h1
check "hook is silent in headless runs"               'q h1 | jq -e "length==0" >/dev/null'
check "hook survives garbage input"                   'echo "x" | bash "$HOOKU" >/dev/null 2>&1; [[ $? -eq 0 ]]'
check "hook survives a corrupt state file"            'cp .harness/.step_state.json $LOGD/st; echo nope > .harness/.step_state.json; hk wreck-it-ralph:coder "$T" k1; rc=$?; cp $LOGD/st .harness/.step_state.json; [[ $rc -eq 0 ]] && q k1 | jq -e "length==1" >/dev/null'
rm .harness/usage-queue.jsonl; hk wreck-it-ralph:coder "$T" c1
$S end >/dev/null 2>&1
check "end records usage without ledger add"          'line c1 | jq -e "length==1 and .[0].agent==\"coder\"" >/dev/null'
$S summary x 0 >/dev/null 2>&1
check "summary marks the run ended"                   '[[ "$(jq -r .run_ended .harness/.step_state.json)" == true ]]'
P0="$(mktemp -d)"; cd "$P0"; git init -q; hk wreck-it-ralph:coder "$T" n1
check "hook is silent without a harness"              '[[ ! -e "$P0/.harness" ]]'

new_project 2; T="$LOGD/hook.jsonl"; fx_transcript "$T" claude-opus-5-5 # outside the project: begin refuses a dirty tree
set_cfg '.budget.max_cost_usd=0.01'
$S begin --new-run >/dev/null 2>&1; $S task coder >/dev/null; hk wreck-it-ralph:coder "$T" c1
check "max_cost_usd counts estimated cost"            'out_has "^REMAINING_USD=0$" $S budget && $S end 2>/dev/null | grep -q "^CODE=10$"'
FID="$(.harness/feature-list.sh next | cut -f1)"
$S unlock >/dev/null; $S begin --new-run >/dev/null 2>&1; .harness/feature-list.sh fail "$FID" "broke" >/dev/null; $S task coder >/dev/null; hk wreck-it-ralph:coder "$T" e1
check "an escalated step is queued as escalated"      'q e1 | jq -e ".[0].escalated==true" >/dev/null'
$S end >/dev/null 2>&1

check "headless exports the marker"                   'grep -q "^export HARNESS_HEADLESS=1" "$ROOT/scripts/harness-run.sh"'
check "/run no longer records the ledger itself"      '! grep -q "step.sh ledger add" "$ROOT/commands/run.md" && grep -q "recorded automatically" "$ROOT/commands/run.md"'
check "plugin registers SubagentStop"                 'jq -e ".hooks.SubagentStop[0].hooks[0].command | test(\"usage-hook.sh\")" "$ROOT/hooks/hooks.json" >/dev/null'

echo "cost: tool limits"
CODER_TOOLS='tools: Bash, Read, Edit, Write, NotebookEdit, Glob, Grep, WebFetch, WebSearch, Monitor, TaskStop, mcp__playwright__*'
check "coder and initializer list their tools" 'grep -qxF "$CODER_TOOLS" "$ROOT/agents/coder.md" && grep -qxF "$CODER_TOOLS" "$ROOT/agents/initializer.md"'
check "tester lists its tools"                 'grep -qxF "tools: Bash, Read, Edit, Write, Glob, Grep, Monitor, TaskStop, mcp__playwright__*" "$ROOT/agents/tester.md"'
check "curator lists its tools"                'grep -qxF "tools: Bash, Read, Edit, Write, Glob, Grep" "$ROOT/agents/curator.md"'
args_of() { grep -- "$1 agent" "$LOGD/slim.log" | head -n1; } # the claude call whose system prompt is that role
slim_run() { rm -f "$LOGD/slim.raw"; env "$@" FAKE_ARGS_LOG="$LOGD/slim.raw" .harness/run.sh --once >$LOGD/slim.out 2>&1; awk '/^-p /{if (r) print r; r=$0; next} {r=r " " $0} END {if (r) print r}' "$LOGD/slim.raw" > "$LOGD/slim.log"; }
new_project 1
slim_run FAKE_SLIM_FLAGS=1
check "headless limits the coder's tools"      'args_of CODER | grep -q -- "--tools Bash,Read,Edit,Write,NotebookEdit,Glob,Grep,WebFetch,WebSearch,Monitor,TaskStop --disable-slash-commands"'
check "headless limits the tester's tools"     'args_of TESTER | grep -q -- "--tools Bash,Read,Edit,Write,Glob,Grep,Monitor,TaskStop --disable-slash-commands"'
check "no MCP file: user MCP is left alone"    '! args_of CODER | grep -q -- "--strict-mcp-config"'
new_project 1; echo '{"mcpServers":{}}' > .harness/mcp.json; set_trusted_cfg '.mcp_config=".harness/mcp.json"'
slim_run FAKE_SLIM_FLAGS=1
check "with an MCP file only that one loads"   'args_of CODER | grep -q -- "--strict-mcp-config"'
new_project 1
slim_run FAKE_SLIM_FLAGS=
check "an older CLI gets none of the flags"    '[[ -n "$(args_of CODER)" ]] && ! grep -qE -- "--tools |--disable-slash-commands|--strict-mcp-config" "$LOGD/slim.log"'
new_project 1; mkdir -p .harness/agents; cp "$ROOT/agents/coder.md" .harness/agents/coder.md; set_trusted_cfg '.'
slim_run FAKE_SLIM_FLAGS=1
check "an overridden agent keeps every tool"   '[[ -n "$(args_of CODER)" ]] && ! args_of CODER | grep -q -- "--tools " && args_of TESTER | grep -q -- "--tools "'
new_project 1; set_cfg '.preset="web"'; H0="$(mktemp -d)"
check "doctor warns about a missing playwright server" 'HOME="$H0" out_has "no MCP server named playwright" .harness/doctor.sh'
echo '{"mcpServers":{"playwright":{"command":"npx"}}}' > .mcp.json
check "doctor is quiet once the project names it"      '! HOME="$H0" out_has "no MCP server named playwright" .harness/doctor.sh'
rm .mcp.json; echo '{"mcpServers":{"playwright":{"command":"npx"}}}' > "$H0/.claude.json"
check "doctor accepts a user-level server"             '! HOME="$H0" out_has "no MCP server named playwright" .harness/doctor.sh'

echo "cost: bounded progress reads"
entry() { printf '## %s\n%s\n\n' "$1" "$2"; }
new_project 1
{ printf '# Progress log\n\n'; entry E1 "about F001 first"; entry E2 "F001 again"; entry E3 "F001 third"; entry E4 "only F0010 here"; entry E5 "other"; entry E6 "x"; entry E7 "y"; entry E8 "z"; } > .harness/progress.md
OUT="$($S progress F001)"
heads() { grep '^## ' <<<"$1" | tr '\n' ' '; }
check "progress: newest three plus two about the feature, in file order" '[[ "$(heads "$OUT")" == "## E2 ## E3 ## E6 ## E7 ## E8 " ]]'
check "progress without an id shows the newest three" '[[ "$(heads "$($S progress)")" == "## E6 ## E7 ## E8 " ]]'
{ printf '# Progress log\n\n'; entry E1 "small"; entry BIG "$(head -c 20000 /dev/zero | tr '\0' a)"; } > .harness/progress.md
check "progress is cut at 8192 bytes and says so" '[[ "$($S progress | wc -c)" -le 8192 ]] && out_has "cut: full log in .harness/progress.md" $S progress'
printf '# Progress log\n\nplain notes only\n' > .harness/progress.md
check "progress prints a log without entries"     'out_has "plain notes only" $S progress'
rm .harness/progress.md
check "progress copes with no log"                '$S progress F001 >/dev/null 2>&1'
check "coder and tester use the bounded read"     'grep -q "step.sh progress" "$ROOT/agents/coder.md" && grep -q "step.sh progress" "$ROOT/agents/tester.md"'

echo "cost: every counts from the last success"
new_project 1
set_trusted_cfg '.pipeline = [{agent:"coder"}, {agent:"curator", every:3, blocking:false}]'
at() { jq --argjson n "$1" '.session = $n | .target = "F001"' .harness/.step_state.json > .harness/st && mv .harness/st .harness/.step_state.json; $S task curator; }
$S begin --new-run >/dev/null 2>&1
check "not due before N sessions"              '[[ "$(at 2)" == "SKIP: runs every 3 sessions" ]]'
check "a missed run is caught up"              '[[ "$(at 4)" != SKIP:* ]]'
$S note curator failed x >/dev/null
check "a failed note does not count"           '[[ "$(at 4)" != SKIP:* ]]'
$S note curator ok x >/dev/null
check "after a success it waits N sessions"    '[[ "$(at 5)" == SKIP:* && "$(at 6)" == SKIP:* && "$(at 7)" != SKIP:* ]]'
check "an empty success marker is repaired"    ': > .harness/.step_last.json; $S note curator ok x >/dev/null 2>&1 && jq -e ".curator" .harness/.step_last.json >/dev/null'
check "the success marker is git-ignored"      'grep -qxF .step_last.json .harness/.gitignore'
new_project 1; set_trusted_cfg '.pipeline = [{agent:"coder"}, {agent:"curator", every:1, blocking:false}]'
.harness/run.sh --once >$LOGD/ev.log 2>&1
check "headless records a successful step"     'jq -e ".curator == 1" .harness/.step_last.json >/dev/null'
tagged_project_cost() { new_project 2; jq '.features[0].tags=["a"] | .features[1].tags=["b"]' .harness/feature_list.json > .harness/x && mv .harness/x .harness/feature_list.json; .harness/feature-list.sh lock >/dev/null; set_trusted_cfg '.parallel.max_workers = 2'; }
tagged_project_cost; .harness/run.sh --once >$LOGD/par.log 2>&1
check "parallel coders are recorded with their model" 'jq -es "[.[] | select(.agent==\"coder\")] | length == 2 and all(.[]; .model == \"sonnet\")" .harness/ledger.jsonl >/dev/null'
check "/run treats a FAIL verdict as a finished step" 'grep -q "FAIL verdict did its job" "$ROOT/commands/run.md"'

echo "cost: step.sh next"
kvn() { sed -n "s/^$1=//p" <<<"$OUT" | head -n1; }
nx() { OUT="$($S next "$@" 2>"$LOGD/next.err")"; }
sess() { cat .harness/session_count; }
new_project 2; FL=.harness/feature-list.sh
nx --new-run </dev/null
check "next opens a session on the coder"      '[[ "$(kvn ACTION)" == agent && "$(kvn STEP)" == coder && "$(kvn TYPE)" == wreck-it-ralph:coder && "$(kvn MODEL)" == sonnet && "$(kvn SESSION)" == 1 ]] && grep -q "^---TASK---$" <<<"$OUT" && grep -q "Target feature: F001" <<<"$OUT"'
nx </dev/null
check "next without --prev repeats the step"   '[[ "$(kvn STEP)" == coder && "$(kvn SESSION)" == 1 && "$(sess)" == 1 ]]'
$FL claim F001 >/dev/null
nx --prev ok <<<"coder done"
check "next moves to the tester"               '[[ "$(kvn STEP)" == tester && "$(kvn SESSION)" == 1 ]] && grep -q "coder ok: coder done" .harness/sessions/001-notes.md'
$FL pass F001 >/dev/null
nx --prev ok <<<"verified"
check "next ends and begins in one call"       'grep -q "^SESSION_END=1 | 1/2 passing" <<<"$OUT" && [[ "$(kvn STEP)" == coder && "$(kvn SESSION)" == 2 && "$(kvn TARGET)" == F002 ]]'
check "a session with no queued usage warns"   'grep -q "^WARN=no usage recorded for step coder" <<<"$OUT"'
nx --prev failed <<<"agent crashed"
check "a failed blocking step ends the session" 'grep -q "^SESSION_END=2 " <<<"$OUT" && [[ "$(kvn SESSION)" == 3 && "$(kvn STEP)" == coder ]] && ! grep -q "tester" .harness/sessions/002-notes.md'
$FL claim F002 >/dev/null; nx --prev ok <<<"c"; $FL pass F002 >/dev/null; nx --prev ok <<<"t"
check "next stops when done"                   '[[ "$(kvn ACTION)" == stop && "$(kvn CODE)" == 0 ]] && grep -q "^SESSION_END=" <<<"$OUT"'
nx </dev/null
check "next after the stop stays stopped"      '[[ "$(kvn ACTION)" == stop ]]'

new_project 1; T="$LOGD/hook.jsonl"; fx_transcript "$T" claude-opus-5-5
nx --new-run </dev/null; hk wreck-it-ralph:coder "$T" r1; .harness/feature-list.sh claim F001 >/dev/null; nx --prev ok <<<"c"; hk wreck-it-ralph:tester "$T" r2; .harness/feature-list.sh pass F001 >/dev/null; nx --prev ok <<<"t"
check "recorded usage gives no warning"        '! grep -q "no usage recorded" <<<"$OUT" && line r2 | jq -e ".[0].agent==\"tester\"" >/dev/null'

new_project 1; echo dirty > dirty.txt; nx --new-run </dev/null
check "next passes begin refusals through"     '[[ "$(kvn ACTION)" == stop && "$(kvn CODE)" == 4 ]]'
new_project 1; nx --new-run --max-sessions 0 </dev/null
check "next passes the session cap through"    '[[ "$(kvn ACTION)" == stop && "$(kvn CODE)" == 2 ]]'
new_project 1; set_trusted_cfg '.pipeline = [{name:"prep", use:"cmd:touch .harness/ran.flag"}, {agent:"coder"}]'; nx --new-run </dev/null
check "next runs cmd steps itself"             '[[ -f .harness/ran.flag && "$(kvn STEP)" == coder ]]'
new_project 1; set_trusted_cfg '.pipeline = [{name:"lint", use:"skill:lint-check"}]'; nx --new-run </dev/null
check "next gives extensions their prompt and task" '[[ "$(kvn TYPE)" == general-purpose && "$(kvn STEP)" == lint ]] && grep -q "Use the Skill tool" <<<"$OUT" && grep -q "Target feature: F001" <<<"$OUT"'
new_project 1; set_trusted_cfg '.contract.mode = "all" | .replay = {adapter:"cli", command:"echo"}'; nx --new-run </dev/null
check "next drives contract steps first"       '[[ "$(kvn STEP)" == contract && "$(kvn TYPE)" == wreck-it-ralph:coder ]] && grep -q "CONTRACT PROPOSAL" <<<"$OUT"'
nx --prev ok <<<"did nothing"
check "a stuck contract does not loop forever" '[[ "$(kvn ACTION)" == agent || "$(kvn ACTION)" == stop ]] && [[ "$(sess)" -le 4 ]]'
new_project 1; set_trusted_cfg '.pipeline = [{agent:"tester", when:"claimed"}]'; nx --new-run </dev/null
check "sessions that skip everything end in a stop" '[[ "$(kvn ACTION)" == stop && "$(kvn CODE)" == 3 ]]'
check "/run uses next"                         'grep -q "step.sh next --new-run" "$ROOT/commands/run.md" && ! grep -q "step.sh spawn-info" "$ROOT/commands/run.md"'

echo "cost: review findings"
usage_project
set_cfg '.pricing["claude-opus-5-5"].input = "4"'
$S ledger collect >$LOGD/r1.log 2>&1
check "a bad price override falls back, with a warning"  'grep -q "config.pricing" $LOGD/r1.log && line a1 | jq -e ".[0].cost_usd==0.013016" >/dev/null'
usage_project; rec r9 claude-opus-5-5 0 0 0 100 | jq -c '.timestamp = 12345' >> "$T"; $S ledger collect >/dev/null 2>&1
check "an odd field type does not drop the agent"        'line a1 | jq -e ".[0].output_tokens==250" >/dev/null'
usage_project; rm "$T"; mkdir "$T"; $S ledger collect >$LOGD/r2.log 2>&1
check "a transcript that cannot be parsed is reported"   'grep -q "a1" $LOGD/r2.log && grep -q "\"a1\"" .harness/usage-queue.jsonl'
usage_project claude-opus-5-5-20261101; $S ledger collect >/dev/null 2>&1
check "a dated model id gets the family price"           'line a1 | jq -e ".[0].cost_usd==0.013016" >/dev/null'
usage_project claude-fable-5-2; $S ledger collect >/dev/null 2>&1
check "fable models are priced"                          'line a1 | jq -e ".[0].cost_usd > 0" >/dev/null'
usage_project; $S ledger collect >/dev/null 2>&1; jq -c 'if .agent_id == "a1" then .output_tokens = 7 else . end' .harness/ledger.jsonl > "$LOGD/led" && cp "$LOGD/led" .harness/ledger.jsonl
$S ledger collect >/dev/null 2>&1
check "an unchanged transcript is not read again"        'line a1 | jq -e ".[0].output_tokens==7" >/dev/null'
new_project 1; set_cfg '.budget.max_cost_usd=5'; T="$LOGD/unpriced.jsonl"; fx_transcript "$T" mystery-9
$S begin --new-run >/dev/null 2>&1; $S task coder >/dev/null; hk wreck-it-ralph:coder "$T" m1
OUT="$($S end 2>/dev/null)"
check "a cost cap that cannot see a model says so"       'grep -q "^WARN=.*max_cost_usd.*mystery-9" <<<"$OUT"'

new_project 1; T="$LOGD/ext.jsonl"; fx_transcript "$T" claude-opus-5-5
set_trusted_cfg '.pipeline = [{name:"lint", use:"skill:lint-check"}]'
$S begin --new-run >/dev/null 2>&1; $S task lint >/dev/null; hk general-purpose "$T" x1; hk Explore "$T" x2
check "hook queues the agent an extension step launches" 'q x1 | jq -e ".[0].step==\"lint\" and .[0].run>0" >/dev/null && q x2 | jq -e "length==0" >/dev/null'
new_project 1; T="$LOGD/hl.jsonl"; fx_transcript "$T" claude-opus-5-5
HARNESS_HEADLESS=1 $S begin --new-run >/dev/null 2>&1; HARNESS_HEADLESS=1 $S task coder >/dev/null
hk wreck-it-ralph:coder "$T" y1; hk general-purpose "$T" y2
check "another session is not charged to a headless run" 'q y1 | jq -e ".[0].run==0" >/dev/null && q y2 | jq -e "length==0" >/dev/null'

new_project 2; FL=.harness/feature-list.sh
nx --new-run </dev/null; $FL claim F001 >/dev/null; nx --prev ok --step coder <<<"c"
nx --prev ok --step coder <<<"sent twice"
check "a repeated report does not answer the next step"  '[[ "$(kvn STEP)" == tester ]] && ! grep -q "sent twice" .harness/sessions/001-notes.md && ! grep -q "tester ok" .harness/sessions/001-notes.md'
mkdir -p .harness/tmp/next.lock; echo $$ > .harness/tmp/next.lock/pid
check "two next calls cannot run at once"                '! $S next </dev/null >/dev/null 2>$LOGD/lock.log && grep -q "already running" $LOGD/lock.log'
echo 999999 > .harness/tmp/next.lock/pid; nx </dev/null
check "a lock left by a dead process is taken over"      '[[ "$(kvn STEP)" == tester && ! -d .harness/tmp/next.lock ]]'
check "/run names the step and allows a long call"       'grep -q -- "--step" "$ROOT/commands/run.md" && grep -q "600000" "$ROOT/commands/run.md"'

new_project 1; set_trusted_cfg '.pipeline = [{agent:"coder"}, {name:"lint", use:"skill:lint-check", optional:true, every:2}]'
nx --new-run </dev/null; nx --prev ok --step coder <<<"c"; nx --prev ok --step coder <<<"c"
for i in 1 2 3 4; do [[ "$(kvn STEP)" == lint ]] && break; nx --prev ok --step "$(kvn STEP)" <<<"c"; done
LS="$(kvn SESSION)"; nx --prev skipped --step lint <<<"not installed"
check "a skipped step gives no usage warning"            '! grep -q "no usage recorded for step lint" <<<"$OUT"'
check "a skipped every-N step waits N sessions again"    'jq -e --argjson n "$LS" ".lint == \$n" .harness/.step_last.json >/dev/null'
new_project 1; set_cfg '.preset="web"'; H1="$(mktemp -d)"
jq -n --arg p "$(pwd -P)" '{projects: {($p): {mcpServers: {playwright: {command: "npx"}}}}}' > "$H1/.claude.json"
check "doctor accepts a local-scope playwright server"   '! HOME="$H1" out_has "no MCP server named playwright" .harness/doctor.sh'

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  echo; echo "passed: $PASS  failed: $FAIL"
  [[ $FAIL -eq 0 ]]
fi
