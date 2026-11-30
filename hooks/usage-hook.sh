#!/bin/bash
# SubagentStop hook: note where a harness agent's transcript is, so the gate can record its usage later
# (.harness/step.sh ledger collect). It only appends one line to .harness/usage-queue.jsonl.
#
# Writes nothing outside a harness project, in headless runs (the runner records those from the CLI's own
# output), or for other agents that no open loop step launched. It must never disturb the session:
# every path exits 0.

[[ -z "${HARNESS_HEADLESS:-}" ]] || exit 0
command -v jq >/dev/null 2>&1 || exit 0

input="$(cat)"
field() { jq -r --arg k "$1" '.[$k] // empty' <<<"$input" 2>/dev/null; }

dir="$(field cwd)"
[[ -n "$dir" && -d "$dir" ]] || exit 0
if [[ ! -f "$dir/.harness/config.json" ]]; then
  dir="$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null)" || exit 0
  [[ -f "$dir/.harness/config.json" ]] || exit 0
fi

agent="$(field agent_id)"; type="$(field agent_type)"; transcript="$(field agent_transcript_path)"
[[ -n "$agent" && -n "$transcript" ]] || exit 0

state="$(jq -c 'select(type == "object")' "$dir/.harness/.step_state.json" 2>/dev/null)"
[[ -n "$state" ]] || state='{}'
# An agent belongs to the run when an interactive session is open and it is the type the current step launches.
# Anything else running beside the loop (another chat, a headless run next to it) is not charged to the run:
# harness agents are still recorded, outside any run.
mine="$(jq -r --arg t "$type" '.in_session == true and .headless != true and .step_type == $t' <<<"$state" 2>/dev/null)"
[[ "$mine" == true || "$type" == wreck-it-ralph:* ]] || exit 0

jq -cn --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --argjson st "$state" --arg a "$agent" --arg type "$type" \
  --arg t "$transcript" --arg main "$(field transcript_path)" --arg uuid "$(field session_id)" --argjson mine "${mine:-false}" '
  $mine as $in
  | {at: $at, run: (if $in then ($st.run // 0) else 0 end), session: (if $in then ($st.session // 0) else 0 end),
     step: (if $in and (($st.step_name // "") != "") then $st.step_name else ($type | sub("^.*:"; "")) end),
     escalated: ($in and ($st.step_escalated == true)),
     agent_id: $a, agent_type: $type, transcript: $t, main_transcript: $main, session_uuid: $uuid}' \
  >> "$dir/.harness/usage-queue.jsonl" 2>/dev/null || echo "wreck-it-ralph: could not queue agent usage" >&2
exit 0
